package SCALAPACKAGE.feature.binary

import java.net.URI
import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.{BinaryAnswer, BinaryAsked, BinaryFeature, BinaryLinkDialect, BinaryTold}
import SCALAPACKAGE.utility.{Fetcher, Json, MakeFetchDef, Media, OptionUtility, ResultBody, Transfer}
import SCALAPACKAGE.utility.struct.Struct

// An upload session at a link's URL. A token is the record of one that a slot
// can take up again: its URL is a capability, so the whole of it is a secret.
private[binary] object LinkSession {

  import BinarySessions.{asList, asMap}
  import LinkRequest.mapOf

  val OctetMedia = "application/octet-stream"

  // The most that is read of the JSON in a far end's answer.
  private val AnswerMax = 65536

  // What a session that is no more answers a request to end it. A 499 is the
  // answer of one that has just been cancelled.
  private val Ended = Seq(404, 410, 499)

  def taken(status: Int): Boolean = 200 <= status && status < 300

  private def invalid(ctx: Context, why: String): SdkError =
    ctx.makeError("binary_resume_invalid", "The resume token does not fit this upload: " + why + ".")

  // How the upload session that an entity is ends, by the operation that its API
  // has for it.
  private def ending(ctx: Context, token: Object): String = {
    val entity = Struct.getprop(Struct.getprop(ctx.config, "entity", null), Struct.getprop(token, "entity", ""), null)
    val session = Struct.getprop(entity, "session", null)
    val abort = Struct.getprop(session, "abort", null)
    val action = Struct.getprop(abort, "action", null)
    if (BinarySessions.Parts != Struct.getprop(session, "dialect", null)) "call its remove() to end it"
    else if (abort == null) "its API has no operation that gives it up"
    else "call its " + Struct.getprop(abort, "op", null) + "(" +
      (if (action == null) "null" else "java.util.Map.of(\"$action\", \"" + action + "\")") + ", null) to give it up"
  }

  // A slot's own session token; `rather` is what to do with an entity's.
  private def slotToken(ctx: Context, offered: Object, rather: String): JMap[String, Object] = {
    val token = Helpers.toMapAny(offered)
    if (token == null || BinarySessions.Token != token.get("binary$")) {
      throw invalid(ctx, "it is not an upload session's")
    }
    if (!token.get("slot").isInstanceOf[String]) {
      throw invalid(ctx, "it is of an entity that is itself a session: " + rather)
    }
    token
  }

  private def tokenUrl(ctx: Context, token: JMap[String, Object]): URI = {
    val url = token.get("url") match { case s: String => LinkRequest.parsed(s); case _ => null }
    if (url == null || !("http" == url.getScheme || "https" == url.getScheme)) {
      throw invalid(ctx, "its URL is not one of http or https")
    }
    if (url.getRawUserInfo != null) throw invalid(ctx, "its URL holds a user name or a password")
    url
  }

  // A token the caller kept, checked against the call that would use it.
  def resumed(ctx: Context, offered: Object, call: BinaryCall, dialects: Seq[Object]): JMap[String, Object] = {
    val token = slotToken(ctx, offered, "give it to that entity's resume()")
    if (call.name != token.get("entity") || call.slot != token.get("slot")) {
      throw invalid(ctx, "it is for another entity or slot")
    }
    if (!dialects.contains(token.get("dialect"))) {
      throw invalid(ctx, if (dialects.isEmpty) "what it is given to is not written in an upload session"
        else "it is for another kind of upload session")
    }
    if (!Transfer.sameMatch(ctx, token.get("match"), call.matchData)) throw invalid(ctx, "it is for another record")
    val offset = BinarySessions.wholeOf(token.get("offset"))
    val size = BinarySessions.wholeOf(token.get("size"))
    if (offset == null || size == null || size < offset) {
      throw invalid(ctx, "it holds no whole offset within a whole size")
    }
    token.get("sha256") match {
      case null =>
      case s: String if BinarySessions.Digest.matcher(s).matches() =>
      case _ => throw invalid(ctx, "it holds a digest that is no SHA-256")
    }
    val url = tokenUrl(ctx, token).toString
    if (call.far != null && url != call.far.url) throw invalid(ctx, "it is of a session at another link")
    val end = LinkRequest.endOf(token.get("expires"))
    if (end != null && end.at <= System.currentTimeMillis()) {
      featureOf(ctx).dropSession(url)
      throw ctx.makeError("binary_session_expired", "The upload session ended at " + end.text + ": open a new one.")
    }
    val own = new LinkedHashMap[String, Object](token)
    own.putAll(mapOf("url" -> url, "offset" -> offset, "size" -> size))
    own
  }

  private def featureOf(ctx: Context): BinaryFeature = ctx.client.binaryFeature.asInstanceOf[BinaryFeature]

  // The link that a token stands for, with the headers that the model states:
  // what an answer stated is no part of a token.
  def tokenLink(token: JMap[String, Object], fact: JMap[String, Object], from: URI): Link = {
    val link = new Link(LinkRequest.parsed(token.get("url")), from, fact)
    link.headers = LinkRequest.headerTexts(Struct.getprop(fact.get("send"), "headers", null))
    link.completes = asMap(token.get("completes"))
    link
  }

  // What an upload session's dialect puts on the wire at a URL, by its plugin.
  // It is asked for before any request, so that a file which it cannot take opens
  // no session. The source is null where the call was given up on.
  def dialect(feature: BinaryFeature, call: BinaryCall, fact: JMap[String, Object], source: BinarySourceBase,
      size: java.lang.Long): BinaryLinkDialect = {
    val dialect = feature.pluginOf[BinaryLinkDialect](call, BinarySessions.pluginOf(fact.get("session")),
      "This upload session")
    val why = if (source == null) null
      else if (size == null && dialect.sized) "put() needs the size of what it sends to this upload " +
        "session: give a source that knows it, or the size option."
      else if (size != null && 0L == size && !dialect.empty) "This upload session takes no empty file."
      else null
    if (why != null) throw call.entctx.makeError("binary_source_refused", why)
    dialect
  }

  // One request at a session's URL, with a transfer record of its own: the call's
  // is the whole upload's, and `retry` reads here which request is an append.
  def request(ctx: Context, link: Link, asked: BinaryAsked, source: BinarySourceBase, size: java.lang.Long): Response = {
    LinkRequest.admit(ctx, link, asked.method, null)
    val slot = if (ctx.transfer == null) null else ctx.transfer.get("slot")
    val transfer = mapOf("slot" -> (if (slot == null) "" else slot), "direction" -> "write", "via" -> "link",
      "link" -> link.fact, "leg" -> java.lang.Boolean.TRUE, "append" -> java.lang.Boolean.valueOf(source != null),
      "size" -> size, "count" -> java.lang.Long.valueOf(0L), "attempt" -> java.lang.Integer.valueOf(0))

    val headers = new LinkedHashMap[String, Object]()
    if (source != null) headers.put("content-type", OctetMedia)
    headers.putAll(link.headers)
    headers.remove("content-length")
    headers.putAll(asked.headers)
    val sent = mapOf("method" -> asked.method, "signal" -> ctx.ctrl.signal, "transfer" -> transfer,
      "headers" -> headers)

    val plan = if (source == null) null else new BodyPlan(Seq(source), String.valueOf(headers.get("content-type")))
    val response =
      try {
        if (plan != null) MakeFetchDef.planBody(ctx, plan, sent, transfer)
        LinkRequest.answered(ctx, LinkRequest.ask(ctx, link, sent))
      }
      catch {
        // A source that failed as it was read says why; the transport names itself.
        case _: Exception if plan != null && plan.failure != null && !ctx.ctrl.cancelled => throw plan.refusal(ctx)
      }
      finally if (plan != null) plan.release()
    LinkRequest.noted(ctx, link, response)
    response
  }

  // The JSON of an answer as data, or null where it holds none, or more than is
  // read of one.
  def jsonOf(response: Response): Object = {
    val kind = Response.headerValue(response.headers, "content-type")
    if (kind.nonEmpty && !Media.isJsonMedia(kind)) null
    else Json.parseOrNull(Media.jsonText(ResultBody.boundedText(response, AnswerMax)))
  }

  // The link that a token's session was handed out by, and the operation and the
  // point that state it.
  private final class Handed(val by: Filed, val fact: JMap[String, Object], val point: JMap[String, Object])

  // A session has no operation of its own to end it: one that hands it out says
  // whether it may be.
  private def handedBy(ctx: Context, token: JMap[String, Object]): Handed = {
    val entity = String.valueOf(token.get("entity"))
    val ways = scala.collection.mutable.ArrayBuffer[Handed]()
    asMap(Struct.getpath(ctx.config, java.util.List.of("entity", entity, "op"))).forEach((op, defn) =>
      asList(Struct.getprop(defn, "points", null)).forEach { point =>
        val action = Struct.getprop(Struct.getprop(point, "select", null), "$action", null) match {
          case s: String if s.nonEmpty => s
          case _ => null
        }
        asList(Struct.getprop(point, "links", null)).forEach { stated =>
          val fact = asMap(stated)
          if ("write" == fact.get("dir") && token.get("slot") == fact.get("slot") && fact.get("session") != null &&
              fact.get("session") == token.get("dialect")) ways += new Handed(Filed(op, action), fact, asMap(point))
        }
      })
    if (ways.isEmpty) {
      if ("link" != entity || "" != token.get("slot") || BinarySessions.pluginOf(token.get("dialect")) == null) {
        throw invalid(ctx, "it is of no slot that this SDK writes in an upload session")
      }
      LinkRequest.directAllowed(ctx)
      return new Handed(null, IndirectPlugin.farFact("write", null, token.get("dialect")), null)
    }
    val allowed = OptionUtility.option(ctx, OptionUtility.DERIVED.allowop)
    ways.find(way => Helpers.opKeys(entity, way.by).stream().anyMatch(key => OptionUtility.allows(allowed, key)))
      .getOrElse {
        val by = ways.head.by
        throw ctx.makeError("point_op_allow", "Operation \"" + by.op + (if (by.action == null) "" else ":" + by.action) +
          "\" not allowed by SDK option " + OptionUtility.path("allow.op") + " value: \"" +
          LinkRequest.optionText(ctx, "allow.op") + "\"")
      }
  }

  // Ends an upload session at its URL, by a request of no operation.
  def abandon(root: Context, offered: Object, ctrl: JMap[String, Object]): Unit = {
    val feature = featureOf(root)
    val transfer = mapOf("slot" -> "", "direction" -> "write", "count" -> java.lang.Long.valueOf(0L))
    LinkRequest.hookless(root, ctrl, transfer) { ctx =>
      if (java.lang.Boolean.FALSE == feature.optionsOf.get("write")) throw feature.denied(ctx, "write")
      val token = new LinkedHashMap[String, Object](slotToken(ctx, offered, ending(ctx, offered)))
      val handed = handedBy(ctx, token)
      ctx.point = if (handed.point == null) null else new LinkedHashMap[String, Object](handed.point)
      token.put("url", tokenUrl(ctx, token).toString)
      val link = tokenLink(token, handed.fact, LinkRequest.parsed(OptionUtility.option(ctx, OptionUtility.OPTION.get("base"))))
      val call = new BinaryCall(null, null, ctx, "", "direct", java.util.Map.of(), "write")
      val response = request(ctx, link, dialect(feature, call, link.fact, null, null).abandon(), null, null)
      if (!taken(response.status) && !Ended.contains(response.status)) {
        throw LinkRequest.failed(ctx, response, "The upload session could not be ended", "binary_link_failed")
      }
      Fetcher.closeBody(response)
      feature.dropSession(link.url.toString)
    }
  }
}

// A session reached at the URL that an answer hands out. The dialect's plugin
// says what each request is and reads what it is answered.
private[binary] final class LinkWay(feature: BinaryFeature, val ctx: Context, of: BinaryCall, link: Link,
    dialect: BinaryLinkDialect, stated: java.lang.Long, token: JMap[String, Object]) extends BinarySessions.Way {

  import BinarySessions.{Read, Said}

  // What an answer says of the session, with its refusal as `err`.
  private final class Reply(val told: BinaryTold, val err: RuntimeException, val after: String)

  private val matched: Object = if (token == null) of.matchData else token.get("match")

  private var size: java.lang.Long = stated

  // Whether this call opened the session, and has not asked it a thing yet.
  private var opened = token == null
  private var ends: LinkEnd = if (token == null) link.ends else LinkRequest.endOf(token.get("expires"))
  private var registered = false

  // The answer by which the upload is complete, and the JSON that it held.
  var last: Response = null
  var answer: Object = null

  val call: String = "put()"

  def signals: Boolean = dialect.signals

  override def grain: Long = dialect.grain

  override def most: Long = dialect.most

  override def empty: Boolean = dialect.empty

  private def known: Long = if (size == null) -1L else size.longValue

  def offset(): Read = {
    val reply = ask("offset", dialect.offset(known), null)
    if (reply.err != null) throw reply.err
    val told = reply.told
    if (told.offset < 0 || Transfer.Unfit == told.size) throw BinarySessions.unfit(ctx)
    val held: java.lang.Long = if (told.size < 0) null else java.lang.Long.valueOf(told.size)
    if (opened && 0 < told.offset) begun(told.offset, if (held == null) size else held, told.complete)
    opened = false
    if (size == null) size = held
    new Read(told.offset, held, if (told.limit < 0) null else java.lang.Long.valueOf(told.limit), told.complete)
  }

  // A session that the API hands out with bytes in it. Nothing shows whose they
  // are, so this file follows them only where the caller resumes it.
  private def begun(offset: Long, whole: java.lang.Long, complete: java.lang.Boolean): Unit = {
    if (java.lang.Boolean.TRUE == complete || (whole != null && whole <= offset)) {
      throw BinarySessions.conflict(ctx, "held a whole file before this call sent any of its own: " +
        "ask the API for another session")
    }
    // No token goes without a size, and neither does the upload.
    if (whole != null) {
      val state = new SessionState()
      state.size = whole
      state.offset = java.lang.Long.valueOf(offset)
      kept(state, true)
      throw BinarySessions.conflict(ctx, "held " + offset + " bytes before this call sent any: give token() " +
        "as the resume option to go on from there, or end it with client.binary.abort() and ask the API " +
        "for another")
    }
  }

  def append(cursor: SessionCursor, offset: Long, length: Long, last: Boolean): Said = {
    val reply = ask("append", dialect.append(offset, length, known, last), cursor.slice(offset, length))
    // An answer that does not say how far it got is as good as lost.
    if (reply.err == null && Transfer.Unfit == reply.told.offset) new Said(-1L, null, BinarySessions.unfit(ctx))
    else new Said(reply.told.offset, reply.told.complete, reply.err, reply.after)
  }

  override def keep(state: SessionState): Unit = kept(state, false)

  // The slot's token from now on. It outlives the call, so its URL is masked
  // for as long as the client lives.
  private def kept(state: SessionState, begun: Boolean): Unit = {
    if (!registered) {
      registered = true
      Transfer.capabilityForms(ctx, link.url).foreach(ctx.utility.cleanAdd(ctx, _))
    }
    val made = LinkRequest.mapOf("binary$" -> BinarySessions.Token, "entity" -> of.name, "slot" -> of.slot,
      "dialect" -> link.fact.get("session"), "match" -> matched, "url" -> link.url.toString, "size" -> state.size,
      "offset" -> state.offset)
    if (state.sha256 != null) made.put("sha256", state.sha256)
    if (ends != null) made.put("expires", ends.text)
    if (!link.completes.isEmpty) made.put("completes", link.completes)
    feature.keepSession(of.owner, of.slot, made, begun)
  }

  // A refusal of the SDK's own ends the upload.
  private def ask(phase: String, asked: BinaryAsked, source: BinarySourceBase): Reply = {
    val response =
      try LinkSession.request(ctx, link, asked, source, size)
      catch {
        case err: RuntimeException if !BinarySessions.refusal(err) => return new Reply(new BinaryTold(), err, null)
      }

    val headers = BinarySessions.lowered(response.headers)
    val taken = LinkSession.taken(response.status) || dialect.partial(response.status)
    val record = if (taken && dialect.bodied) LinkSession.jsonOf(response) else null
    val told = dialect.told(new BinaryAnswer(phase, response.status, headers, record, known))
    if (!taken) {
      return new Reply(told, LinkRequest.failed(ctx, response, "The file could not be written in its " +
        "upload session", "binary_link_failed"), headers.get("retry-after"))
    }
    if (if (told.complete == null) size != null && told.offset == size.longValue else told.complete.booleanValue) {
      last = response
      answer = if (dialect.bodied) record else LinkSession.jsonOf(response)
    }
    Fetcher.closeBody(response)
    val end = LinkRequest.endOf(told.expires)
    if (end != null) ends = end
    new Reply(told, null, null)
  }
}
