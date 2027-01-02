package SCALAPACKAGE.feature.binary

import java.io.InputStream
import java.net.URI
import java.security.SecureRandom
import java.util.{ArrayList, Base64, HexFormat, LinkedHashMap, Locale, List => JList, Map => JMap}
import java.util.concurrent.Future
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.{BinaryFeature, BinaryIndirectPlugin, BinaryLinkDialect}
import SCALAPACKAGE.utility.{Binary, Fetcher, MakeFetchDef, Media, OptionUtility, Plain, PrepareHeaders, Transfer}
import SCALAPACKAGE.utility.struct.Struct

// The binary feature's indirect plugin. A file at a link: one that an operation
// hands out, or one that a caller holds.
object IndirectPlugin extends BinaryIndirectPlugin {

  import LinkRequest.mapOf

  val name: String = "indirect"

  // This near its end, a link that has been used, or that a record held, is
  // asked for again.
  private val Margin = 60000L

  private val FormFile = "file"

  // A URL, or a path from the root of its server: any other text is relative to
  // the path of the answer that it stands in.
  private val Rooted = "(?i)^\\s*(?:[a-z][a-z0-9+.-]*:)?[/\\\\]".r.pattern

  private val Hex = Map(64 -> "sha-256", 128 -> "sha-512")
  private val Base = Map(43 -> "sha-256", 86 -> "sha-512")
  private val DigestField = "(?i)sha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):".r.pattern

  private val Random = new SecureRandom()

  def source(ctx: Context, url: Object, opts: JMap[String, Object]): BinaryFar =
    new BinaryLink(ctx, url, if (opts == null) JMap.of() else opts)

  def read(feature: BinaryFeature, call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object],
      transfer: JMap[String, Object]): Unit = new LinkCall(feature, call, transfer, false).run(opts, ctrl)

  def write(feature: BinaryFeature, call: BinaryCall, source: Object, opts: JMap[String, Object],
      ctrl: JMap[String, Object], transfer: JMap[String, Object]): Unit =
    new LinkCall(feature, call, transfer, false).write(source, opts, ctrl)

  def show(feature: BinaryFeature, call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object],
      transfer: JMap[String, Object]): Unit = new LinkCall(feature, call, transfer, true).run(opts, ctrl)

  def abort(ctx: Context, token: Object, ctrl: JMap[String, Object]): Unit = LinkSession.abandon(ctx, token, ctrl)

  // The first of these that is some text.
  private[binary] def text(given0: Object*): String =
    given0.iterator.map(value => if (value == null) "" else Plain.wireText(value))
      .find(t => t != null && t.nonEmpty).getOrElse("")

  // Null where the link states no field, and names none for the file.
  private[binary] def formOf(stated: Object, named: Object): LinkForm = {
    val file = if (named == null || "" == named) FormFile else String.valueOf(named)
    val fields = new LinkedHashMap[String, Object]()
    val given0 = Plain.nameMap(stated)
    if (given0 != null) given0.forEach((name, value) => if (value != null && file != name) fields.put(name, value))
    if (named == null && fields.isEmpty) null else new LinkForm(fields, file)
  }

  // A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
  // Anything else counts as none.
  private[binary] def digestOf(stated: Object): (String, String) = stated match {
    case given0: String =>
      val text = given0.trim
      val field = DigestField.matcher(text)
      val fielded = field.matches()
      if (!fielded && Hex.contains(text.length) && text.matches("[0-9A-Fa-f]+")) {
        return (Hex(text.length), Base64.getEncoder.encodeToString(HexFormat.of().parseHex(text)))
      }
      val bare = (if (fielded) field.group(1) else text).replaceAll("=+$", "")
      val algorithm = Base.getOrElse(bare.length, null)
      if (algorithm == null || !bare.matches("[A-Za-z0-9+/]+") ||
          (fielded && !text.toLowerCase(Locale.ROOT).startsWith(algorithm))) null
      else (algorithm, bare + "=" * ((4 - bare.length % 4) % 4))
    case _ => null
  }

  private[binary] def urlOf(ctx: Context, stated: Object, base: URI): URI =
    try Fetcher.resolveLocation(base, String.valueOf(stated))
    catch {
      case _: IllegalArgumentException => throw ctx.makeError("binary_link_refused",
        "The file transfer does not use its link: it is not a URL.")
    }

  private[binary] def rooted(url: Object): Boolean = Rooted.matcher(String.valueOf(url)).find()

  // What is known of a file at a link that the caller gave.
  private[binary] def farFact(dir: String, media: Object, session: Object): JMap[String, Object] = {
    val fact = mapOf("url" -> "", "slot" -> "", "dir" -> dir)
    if (media != null) fact.put("media", media)
    if (session != null) fact.put("session", session)
    fact
  }

  // Whether a link the entity's record held can still be used: it states no end,
  // or a time that is not near. A lifetime counts from an answer long past, and an
  // end in a header went with that answer.
  private[binary] def fresh(link: Link, record: Object): Boolean = {
    val expires = link.fact.get("expires")
    if (link.ends != null) !link.ends.lasting && !due(link)
    else !String.valueOf(expires).startsWith(BinarySessions.Header) &&
      BinarySessions.valueAt(expires, record, null) == null
  }

  private[binary] def due(link: Link): Boolean = link.ends != null && link.ends.before(Margin)

  private[binary] def shown(link: Link): JMap[String, Object] = {
    val session = link.fact.get("session")
    val info = mapOf("url" -> link.url.toString, if (session == null) "method" -> link.method else "session" -> session,
      "headers" -> new LinkedHashMap[String, Object](link.headers))
    if (link.form != null) {
      info.put("fields", new LinkedHashMap[String, Object](link.form.fields))
      info.put("file", link.form.file)
    }
    if (link.ends != null) info.put("expires", link.ends.text)
    if ("write" == link.fact.get("dir") && link.fact.get("complete") != null) info.put("complete", endArgs(link))
    info
  }

  // What the operation that ends a write takes beside the arguments of the match.
  private[binary] def endArgs(link: Link): JMap[String, Object] = {
    val args = new LinkedHashMap[String, Object]()
    val action = Struct.getprop(link.fact.get("complete"), "action", null)
    if (action != null) args.put("$action", action)
    args.putAll(link.completes)
    args
  }

  // A server that honours the first request's key would answer it again, with
  // the link that has just been refused.
  private[binary] def rekey(ctx: Context): Unit = {
    val name = BinarySessions.keyHeader(ctx)
    val spec = ctx.spec
    val sent = spec.headers.keySet.stream().filter(_.equalsIgnoreCase(name)).findFirst().orElse(null)
    if (sent == null) return
    spec.headers = new LinkedHashMap[String, Object](spec.headers)
    PrepareHeaders.dropHeaders(spec.headers, Seq(name))
    ctx.client.features.forEach(feature => if ("idempotency" == feature.getName()) feature.preRequest(ctx))
    if (Response.headerValue(spec.headers, name).isEmpty) {
      val key = new Array[Byte](12)
      Random.nextBytes(key)
      spec.headers.put(sent, HexFormat.of().formatHex(key))
    }
  }

  // The form that a link takes its file in, by the encoder that the SDK's own
  // multipart bodies have.
  private[binary] def encodeForm(ctx: Context, form: LinkForm, source: BinarySourceBase, media: String): BodyEncoded = {
    val encode = ctx.utility.codec.get("multipart") match {
      case encoder: Function3[_, _, _, _] => encoder.asInstanceOf[BodyEncoder]
      case _ => throw ctx.makeError("body_codec_missing", "This SDK was generated without a multipart encoder.")
    }
    val fields = new ArrayList[Object]()
    form.fields.keySet.forEach(name => fields.add(mapOf("name" -> name)))
    fields.add(mapOf("name" -> form.file, "binary" -> java.lang.Boolean.TRUE, "media" -> media))
    val formed = ctx.clone()
    formed.point = mapOf("body" -> mapOf("kind" -> "multipart", "fields" -> fields))
    encode(formed, form.fields, mapOf(form.file -> source))
  }
}

// One call by a link: the operation that hands the link out, and within its
// run the leg, the request at the link's URL, or the requests of the upload
// session that it opens.
private final class LinkCall(feature: BinaryFeature, call: BinaryCall, transfer: JMap[String, Object],
    peek: Boolean) {

  import BinarySessions.{asList, asMap}
  import IndirectPlugin.{due, endArgs, text}
  import LinkRequest.mapOf

  // Another link would be answered the same: too large, a wrong range, too often.
  private val Standing = Seq(413, 416, 429)

  private val Gone = Seq(401, 403, 410)

  private var link: Link = null

  // Whether the link is one the entity's record held before the call.
  private var held = false
  private var links = 0
  private var legs = 0

  // The operation's run, whose control holds a failure that is not thrown.
  private var ran: Context = null
  private var source: BinarySourceBase = null

  // What a write was given for an upload session: its options, and the token of
  // one that it takes up again.
  private var opts: JMap[String, Object] = JMap.of()
  private var token: JMap[String, Object] = null

  private val writes = "write" == call.direction

  private val plain = call.select.get("$action") == null

  // The methods that move a file this way.
  private val moving = if (writes) Seq("PUT", "POST", "PATCH") else Seq("GET")

  def run(opts: JMap[String, Object], ctrl: JMap[String, Object]): Unit =
    if (call.far != null) alone(ctrl) else operate(opts, ctrl)

  def write(given0: Object, opts0: JMap[String, Object], ctrl: JMap[String, Object]): Unit = {
    if (opts0 != null) opts = opts0
    source = sourceOf(given0, BinarySessions.signalOf(ctrl))
    transfer.put("total", if (source == null || source.size < 0) null else java.lang.Long.valueOf(source.size))
    try {
      sessions()
      run(opts0, ctrl)
    }
    // A stream that no request came to read is let go all the same.
    finally if (source != null) source.release()
  }

  // What a write was handed, checked before a link to it is asked for. Null
  // where the call is given up on as its stream is read: its run then says so.
  private def sourceOf(given0: Object, signal: Future[_]): BinarySourceBase = {
    val ctx = call.entctx
    if (opts.get("digest") != null) {
      throw ctx.makeError("binary_link_refused", "The digest option sends a header, and a file sent " +
        "to a link goes with none but those that the link states.")
    }
    val read =
      try if (Binary.isStream(given0)) Media.rawBody(ctx, given0, signal) else given0
      catch { case _: RuntimeException if signal != null && signal.isDone => return null }
    val src = Binary.asSource(read)
    if (src == null) {
      throw ctx.makeError("binary_source_refused", "put() takes bytes, a String, a stream or a source " +
        "built by client.binary.")
    }
    if (src.spent) {
      throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one has " +
        "been: build a new one to send it again.")
    }
    src
  }

  // What the upload sessions that this call may open ask of it, checked before
  // any request: a file that none of its links takes is refused at once.
  private def sessions(): Unit = {
    val known = stated()
    if (opts.get("resume") != null) {
      token = LinkSession.resumed(call.entctx, opts.get("resume"), call,
        known.map(_.get("session")).filter(_ != null))
    }
    var refusal: RuntimeException = null
    val fits = stated().iterator.map { fact =>
      try {
        if (fact.get("session") != null) dialect(fact)
        true
      }
      catch { case err: RuntimeException => if (refusal == null) refusal = err; false }
    }.contains(true)
    if (!fits && refusal != null) throw refusal
  }

  // The links of every point that this call may go to.
  private def stated(): Seq[JMap[String, Object]] = call.far match {
    case far: BinaryLink => facts(mapOf("links" -> java.util.List.of(far.fact("write"))))
    case _ =>
      val points = asList(Struct.getpath(call.entctx.config,
        java.util.List.of("entity", call.name, "op", call.op, "points")))
      val action = text(call.select.get("$action"))
      points.toArray.toSeq
        .filter(point => action == text(Struct.getprop(Struct.getprop(point, "select", null), "$action", null)))
        .flatMap(facts)
  }

  private def dialect(fact: JMap[String, Object]): BinaryLinkDialect =
    LinkSession.dialect(feature, call, fact, source, size)

  private def size: java.lang.Long = Seq(opts.get("size"), transfer.get("total"),
    if (token == null) null else token.get("size")).iterator.map(BinarySessions.wholeOf).find(_ != null).orNull

  // The run of the link's own operation, which the leg is a part of.
  private def operate(opts: JMap[String, Object], ctrl: JMap[String, Object]): Unit = {
    val args = if (opts == null) null else opts.get("args")
    if (args != null && !args.isInstanceOf[JMap[_, _]]) {
      throw call.entctx.makeError("request_args_invalid", "The args option is a Map: the fields that the " +
        "operation which answers the link takes.")
    }
    transfer.put("via", "link")
    transfer.put("filed", call.filed)
    transfer.put("held", java.lang.Boolean.valueOf(token != null || !asks))
    val linking: JMap[String, Object] => Boolean = point => facts(point).nonEmpty
    val before: Context => Unit = ctx => this.before(ctx)
    val answered: Context => Unit = ctx => this.answered(ctx)
    transfer.put("linking", linking)
    transfer.put("before", before)
    transfer.put("answered", answered)
    transfer.put("again", again)
    val passed = if (ctrl == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](ctrl)
    passed.put("transfer", transfer)
    val arg = new LinkedHashMap[String, Object](asMap(args))
    arg.putAll(call.select)
    call.run(arg, passed)
    if (writes && !peek && ran != null && ran.ctrl.err == null && complete(ctrl)) ended()
  }

  private val again: (Context, JMap[String, Object]) => Response = (ctx, headers) => fetch(ctx, asking(headers))

  // A session that has done all it was opened for leaves no token.
  private def ended(): Unit =
    if (link != null && link.fact.get("session") != null) feature.dropSession(link.url.toString)

  // The operation that tells the API its bytes have arrived, as any other call
  // of it: false where that fails without a throw. The entity takes the answer
  // only where that is its own record.
  private def complete(ctrl: JMap[String, Object]): Boolean = {
    val complete = if (link == null) null else link.fact.get("complete")
    if (complete == null) return true
    val entity = call.entity
    val ctx = call.entctx
    val told = BinarySessions.copyOf(entity)
    val passed = BinarySessions.innerCtrl(ctx, ctrl)
    val throwing = java.lang.Boolean.FALSE != passed.put("throw", java.lang.Boolean.TRUE)
    try BinaryCall.run(told, String.valueOf(Struct.getprop(complete, "op", null)), endArgs(link), passed)
    catch { case _: RuntimeException if !throwing => return false }

    val field = Struct.getpath(ctx.config, java.util.List.of("entity", entity.getName(), "id", "field"))
    def id(record: Object): String = text(Struct.getprop(record, field, null))
    val own = text(id(entity.heldData()), id(entity.heldMatch()))
    if (own.nonEmpty && own == id(told.heldData())) entity.hold(told.heldData(), told.heldMatch())
    true
  }

  // A link the caller gave: no operation, so no hooks, and held by the
  // client's allow options as direct() is.
  private def alone(ctrl: JMap[String, Object]): Unit = {
    val far = call.far.asInstanceOf[BinaryLink]
    val root = far.ctx.client.getRootCtx()
    LinkRequest.directAllowed(root)
    transfer.put("owner", far)
    transfer.put("again", again)
    LinkRequest.hookless(root, ctrl, transfer) { ctx =>
      if (transfer.get("ifMatch") != null || transfer.get("ifNoneMatch") != null) {
        throw ctx.makeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request for a " +
          "link, and none is asked for here.")
      }
      take(far.link(ctx, call.direction, token != null))
      move(ctx)
      ended()
    }
  }

  // Whether asking again changes nothing at the API: an action hands out
  // links, and a plain load reads. A part's operation is asked for each part.
  private def asks: Boolean = call.parts || !plain || "load" == call.op

  // Another link and its leg stay within the attempts a transfer has.
  private def renewable: Boolean = asks && Math.max(links, legs) <
    BinarySessions.option(feature.optionsOf.get("attempts"), BinarySessions.Attempts)

  // The URL of the operation's own request, which a link in its answer may be
  // relative to.
  private def askedAt(ctx: Context): String = {
    val result = ctx.result
    ctx.result = new Result(null)
    try ctx.utility.makeUrl(ctx)
    catch {
      case _: RuntimeException => throw ctx.makeError("binary_link_refused", "The file transfer does not use " +
        "its link: it is relative to the URL of an answer, and the entity does not hold what that URL is made of.")
    }
    finally ctx.result = result
  }

  // Before the operation's request: the entity's record may hold the link, and
  // a token does. Then nothing is asked, and the answer the steps after it read
  // is empty.
  private def before(ctx: Context): Unit = {
    ran = ctx
    if ((token == null && (call.parts || !plain)) || ctx.out.get("request") != null) return
    val asking = token == null && asks
    if (transfer.get("ifMatch") != null || transfer.get("ifNoneMatch") != null) {
      if (!asking) {
        throw ctx.makeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request for a " +
          "link, and this link is one the entity holds already.")
      }
      return
    }
    val record = ctx.entity.asInstanceOf[SdkEntity].heldData()
    def read(from: String): Link =
      if (token == null) this.read(ctx, record, null, from)
      else LinkSession.tokenLink(token, facts(ctx.point).head, LinkRequest.parsed(from))
    val found = read(ctx.spec.base)
    // Which answer a record came from is not known: a list's has another URL.
    if (asking && (found == null || found.relative || !IndirectPlugin.fresh(found, record))) return
    if (found == null) throw missing(ctx)
    take(if (found.relative) read(askedAt(ctx)) else found)
    held = true
    ctx.result = new Result(null)
    val response = new Response(mapOf("status" -> java.lang.Integer.valueOf(200)))
    ctx.response = response
    ctx.out.put("request", response)
  }

  private def answered(ctx: Context): Unit = {
    var kept = false
    try {
      if (!held) take(stood(ctx))
      if (peek) transfer.put("stated", IndirectPlugin.shown(link))
      else {
        move(ctx)
        // The answer to a plain load is the entity's record, and that to a
        // part's operation the part's.
        kept = !held && (call.parts || (plain && "load" == ctx.op.name))
      }
    }
    finally if (!kept) {
      val result = ctx.result
      result.body = null
      result.text = null
      result.resdata = null
      result.resmatch = null
      ctx.out.put("result", result)
    }
  }

  private def move(ctx: Context): Unit =
    try {
      if (link.fact.get("session") != null) session(ctx)
      else {
        val response = fetch(ctx, asking(JMap.of()))
        if (writes) {
          Fetcher.closeBody(response)
          feature.stored(transfer, response.status, response.headers)
        }
        else {
          // The reader counts the body it reads as an attempt.
          transfer.put("attempt", java.lang.Integer.valueOf(legs - 1))
          transfer.get("receive").asInstanceOf[(Context, Response) => Unit](ctx, response)
        }
      }
    }
    finally transfer.put("leg", java.lang.Boolean.FALSE)

  // The file goes to an upload session in appends. All of them are this one
  // transfer, and one that fails for good leaves the slot its token.
  private def session(ctx: Context): Unit = {
    if (source == null) throw LinkRequest.aborted(ctx)
    val state = new SessionState()
    if (token != null) {
      state.size = token.get("size").asInstanceOf[java.lang.Long]
      state.offset = token.get("offset").asInstanceOf[java.lang.Long]
      state.sha256 = token.get("sha256").asInstanceOf[String]
      state.resumed = true
    }
    val way = new LinkWay(feature, ctx, call, link, dialect(link.fact), size, token)
    transfer.put("link", link.fact)
    transfer.put("leg", java.lang.Boolean.TRUE)
    try feature.sessions.drive(way, state, source, transfer, opts, mapOf("signal" -> ctx.ctrl.signal))
    catch {
      case err: Exception =>
        val known = err match { case e: SdkError => e; case _ => null }
        ctx.result.status = if (known == null) -1 else known.status
        if (state.refused != null || (known != null && "binary_session_expired" == known.code)) ended()
        throw err
    }
    feature.stored(transfer, if (way.last == null) -1 else way.last.status,
      if (way.last == null) null else way.last.headers)
    if (way.answer != null) Helpers.toMapAny(transfer.get("info")).put("answer", way.answer)
  }

  // What a read's leg asks of the file, a resume's own part and validator over
  // the call's.
  private def asking(over: JMap[String, Object]): JMap[String, Object] = {
    val headers = if (writes) new LinkedHashMap[String, Object]() else feature.fileHeaders(transfer)
    headers.putAll(over)
    headers
  }

  // The link in the answer the operation has just had.
  private def stood(ctx: Context): Link = {
    val result = ctx.result
    if (300 <= result.status) {
      throw ctx.makeError("request_status", "request: " + result.status + ": " + result.statusText)
    }
    result.ok = true
    ctx.utility.transformResponse(ctx)
    result.ok = false
    val record = result.resdata match {
      case l: JList[_] => if (l.isEmpty) null else l.get(0).asInstanceOf[Object]
      case one => one
    }
    val found = read(ctx, record, result.headers, text(ctx.out.get("answerUrl"), ctx.spec.url))
    if (found == null) throw missing(ctx)
    found
  }

  // The links a point states for this slot, in this direction: to the file,
  // then to an upload session that the SDK knows. A token goes by one of its own
  // kind alone.
  private def facts(point: Object): Seq[JMap[String, Object]] = {
    val own = asList(Struct.getprop(point, "links", null)).toArray.toSeq.map(Helpers.toMapAny)
      .filter(fact => fact != null && call.slot == fact.get("slot") && call.direction == fact.get("dir"))
    val sessions = own.filter { fact =>
      val session = fact.get("session")
      writes && BinarySessions.pluginOf(session) != null && (token == null || session == token.get("dialect"))
    }
    (if (token == null) own.filter(_.get("session") == null) else Nil) ++ sessions
  }

  // The first of them that the record holds.
  private def read(ctx: Context, record: Object, headers: Object, from: String): Link = {
    def stated(path: Object): Object = BinarySessions.valueAt(path, record, headers)
    def each(paths: Object): JMap[String, Object] = {
      val out = new LinkedHashMap[String, Object]()
      asMap(paths).forEach { (name, path) =>
        val value = stated(path)
        if (value != null) out.put(name, value)
      }
      out
    }
    facts(ctx.point).find(fact => stated(fact.get("url")) match { case null | "" => false; case _ => true }) match {
      case None => null
      case Some(fact) =>
        val url = stated(fact.get("url"))
        val send = asMap(fact.get("send"))
        val at = LinkRequest.parsed(from)
        val found = new Link(IndirectPlugin.urlOf(ctx, url, at), at, fact)
        found.relative = !IndirectPlugin.rooted(url)
        found.form = if (!writes || fact.get("session") != null) null
          else IndirectPlugin.formOf(stated(fact.get("fields")), send.get("file"))
        found.method = text(stated(fact.get("method")), send.get("method"),
          if (!writes) "GET" else if (found.form == null) "PUT" else "POST").toUpperCase(Locale.ROOT)
        found.headers = LinkRequest.headerTexts(send.get("headers"))
        found.headers.putAll(LinkRequest.headerTexts(
          if (fact.get("headers").isInstanceOf[String]) stated(fact.get("headers")) else each(fact.get("headers"))))
        found.completes = each(Struct.getprop(fact.get("complete"), "fields", null))
        found.digest = IndirectPlugin.digestOf(stated(fact.get("digest")))
        found.ends = LinkRequest.endOf(stated(fact.get("expires")))
        found
    }
  }

  private def missing(ctx: Context): SdkError = {
    val action = call.select.get("$action")
    val places = facts(ctx.point).map(fact => text(fact.get("url"))).mkString(" or ")
    ctx.makeError("binary_link_missing", "The binary slot \"" + call.slot + "\" of entity \"" + call.name +
      "\" is " + (if (writes) "written" else "read") + " by a link, and " +
      (if (asks) "the answer to " else "the record that the entity has from ") + call.op +
      (if (action == null) "" else " (" + action + ")") + " holds none at " +
      text(places, "the place the model names") + ".")
  }

  private def take(next: Link): Unit = {
    links += 1
    link = next
    transfer.put("media", text(next.fact.get("media"), "*/*"))
    transfer.put("digest", next.digest)
  }

  // Asks the link's operation again, for a link under a key of its own.
  private def renew(ctx: Context): Unit = {
    val utility = ctx.utility
    val result = ctx.result
    transfer.put("leg", java.lang.Boolean.FALSE)
    transfer.remove("link")
    IndirectPlugin.rekey(ctx)
    ctx.out.remove("request")
    ctx.out.put("request", utility.makeRequest(ctx))
    // The step that waits on this one holds the call's result.
    result.take(ctx.result)
    ctx.result = result
    utility.resultBasic(ctx)
    utility.resultHeaders(ctx)
    utility.resultBody(ctx)
    utility.graphqlErrors(ctx)
    if (result.err != null) throw result.err
    held = false
    take(stood(ctx))
  }

  // The answer that carries the file, or takes it, by a new link where one used
  // before is about to end or the far end refuses the one in hand: once each.
  private def fetch(ctx: Context, headers: JMap[String, Object]): Response = {
    if (link.used && due(link) && renewable) renew(ctx)
    var renewed = false
    var response = leg(ctx, headers)
    def moved: Boolean = if (writes) LinkSession.taken(response.status) else Seq(200, 206).contains(response.status)
    def refused: Boolean = 400 <= response.status && response.status < 500 && !Standing.contains(response.status)
    while (!moved) {
      if (renewed || !refused || !renewable || (writes && !source.replayable)) {
        throw (if (Gone.contains(response.status))
          LinkRequest.failed(ctx, response, "The link to the file is no longer accepted", "binary_link_expired")
        else LinkRequest.failed(ctx, response, "The file could not be " + (if (writes) "written" else "read") +
          " by its link", "binary_link_failed"))
      }
      Fetcher.closeBody(response)
      renew(ctx)
      renewed = true
      response = leg(ctx, headers)
    }
    response
  }

  private def leg(ctx: Context, headers: JMap[String, Object]): Response = {
    val link = this.link
    LinkRequest.admit(ctx, link, link.method, if (moving.contains(link.method)) null else "it is for a " +
      link.method + ", and a file is " + (if (writes) "written" else "read") + " with " + moving.mkString(" or "))

    link.used = true
    legs += 1
    transfer.put("link", link.fact)
    transfer.put("leg", java.lang.Boolean.TRUE)
    ctx.result.status = -1

    val asked = new LinkedHashMap[String, Object](link.headers)
    asked.putAll(headers)
    val sent = mapOf("method" -> link.method, "signal" -> ctx.ctrl.signal, "transfer" -> record(link),
      "headers" -> asked)
    var plan: BodyPlan = null
    val response =
      try {
        if (writes) plan = load(ctx, link, sent) else transfer.put("attempt", java.lang.Integer.valueOf(legs))
        LinkRequest.answered(ctx, feature.ready(ctx, transfer, link.method, () => LinkRequest.ask(ctx, link, sent)))
      }
      catch {
        // A source that failed as it was read says why; the transport names itself.
        case _: Exception if plan != null && plan.failure != null && !ctx.ctrl.cancelled => throw plan.refusal(ctx)
      }
      finally if (plan != null) plan.release()
    if (writes && plan == null) transfer.put("count", transfer.get("total"))
    LinkRequest.noted(ctx, link, response)
    response
  }

  // A request's own: what a late answer to it reads is not what the call has
  // come to by then.
  private def record(link: Link): JMap[String, Object] = mapOf("slot" -> call.slot, "direction" -> call.direction,
    "via" -> "link", "filed" -> call.filed, "leg" -> java.lang.Boolean.TRUE, "link" -> link.fact)

  // Puts the file into a write's request, as it is or in the link's form.
  // A source read as it is sent goes by a plan, any other from memory.
  private def load(ctx: Context, link: Link, sent: JMap[String, Object]): BodyPlan = {
    val headers = sent.get("headers").asInstanceOf[JMap[String, Object]]
    if (source == null) throw LinkRequest.aborted(ctx)
    val media = mediaOf(ctx, link.fact)
    val body: Object =
      if (link.form != null) {
        val encoded = IndirectPlugin.encodeForm(ctx, link.form, source, media)
        headers.put("content-type", encoded.mediaType)
        encoded.body
      }
      else {
        val kind = text(headers.get("content-type"), source.mediaType, media, LinkSession.OctetMedia)
        headers.put("content-type", kind)
        source match {
          case whole: BinarySource => whole.data
          case one => new BodyPlan(Seq(one), kind)
        }
      }
    headers.remove("content-length")
    body match {
      case plan: BodyPlan =>
        MakeFetchDef.planBody(ctx, plan, sent, transfer)
        plan
      case _ =>
        transfer.put("attempt", java.lang.Integer.valueOf(BinaryFeature.num(transfer.get("attempt")).toInt + 1))
        transfer.put("count", java.lang.Long.valueOf(0L))
        sent.put("body", body)
        null
    }
  }

  // The type the model declares for the slot, where it is one and no pattern:
  // that of the operation that writes it directly, else the link's.
  private def mediaOf(ctx: Context, fact: JMap[String, Object]): String = {
    val direct = asList(Struct.getpath(ctx.config,
      java.util.List.of("entity", call.name, "op", call.filed.op, "points"))).toArray.toSeq.find(point =>
      "raw" == Struct.getprop(Struct.getprop(point, "body", null), "kind", null) &&
        call.slot == text(Struct.getprop(Struct.getprop(point, "select", null), "$action", null))).orNull
    Seq(Struct.getprop(Struct.getprop(direct, "body", null), "media", null), fact.get("media"))
      .collectFirst { case media: String if media.nonEmpty && !media.contains("*") => media }.orNull
  }
}

// A file at a URL the caller holds, with a slot handle's methods. There is no
// operation to ask for another link, so its first refusal fails.
private[binary] final class BinaryLink(root: Context, url0: Object, opts: JMap[String, Object]) extends BinaryFarAt {

  import IndirectPlugin.text

  val ctx: Context = root.utility.makeContext(LinkRequest.mapOf("opname" -> "direct"), root)

  private val at: URI = IndirectPlugin.urlOf(ctx, url0, base(ctx))

  // A number of seconds counts from here, not from each call.
  private val ends: LinkEnd = LinkRequest.endOf(opts.get("expires")) match {
    case null => null
    case end => new LinkEnd(end.at, false)
  }

  if (opts.get("session") != null && BinarySessions.pluginOf(opts.get("session")) == null) {
    throw ctx.makeError("binary_link_refused", "The session option of client.binary.link() names no " +
      "upload session that this SDK knows.")
  }
  Transfer.registerCapability(ctx, at)

  def url: String = at.toString

  private def base(ctx: Context): URI =
    LinkRequest.parsed(OptionUtility.option(ctx, OptionUtility.OPTION.get("base")))

  def bytes(opts: JMap[String, Object], ctrl: JMap[String, Object]): Array[Byte] =
    feature.bytes(call("read"), opts, ctrl)

  def put(source: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): BinaryFar = {
    feature.put(call("write"), source, opts, ctrl)
    this
  }

  def stream(opts: JMap[String, Object], ctrl: JMap[String, Object]): InputStream =
    feature.stream(call("read"), opts, ctrl)

  def pipe(sink: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): BinaryFar = {
    feature.pipe(call("read"), sink, opts, ctrl)
    this
  }

  def save(path: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): BinaryFar = {
    feature.save(call("read"), path, opts, ctrl)
    this
  }

  def saveInto(dir: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): BinaryFar = {
    feature.saveInto(call("read"), dir, opts, ctrl)
    this
  }

  def info(): JMap[String, Object] = feature.info(this, "")

  def token(): JMap[String, Object] = feature.token(this, "")

  private[binary] def fact(dir: String): JMap[String, Object] =
    IndirectPlugin.farFact(dir, opts.get("type"), opts.get("session"))

  // The link as a call uses it, one past the end its caller stated refused: an
  // upload that is taken up again goes by the end in its token. The method
  // given is that of a write.
  private[binary] def link(ctx: Context, dir: String, resumes: Boolean): Link = {
    val session = opts.get("session")
    if (session != null && "read" == dir) {
      throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: it opens an " +
        "upload session, which is written and never read.")
    }
    if (!resumes && ends != null && ends.at <= System.currentTimeMillis()) {
      throw ctx.makeError("binary_link_expired", "The link to the file ended at " + ends.text + ".")
    }
    val link = new Link(at, base(ctx), fact(dir))
    link.method = if ("read" == dir) "GET" else text(opts.get("method"), "PUT").toUpperCase(Locale.ROOT)
    link.headers = LinkRequest.headerTexts(opts.get("headers"))
    link.digest = IndirectPlugin.digestOf(opts.get("digest"))
    link.ends = if (session == null) null else ends
    link
  }

  // Never the URL, which is a secret.
  override def toString: String = "{binary$=link}"

  private def feature: BinaryTransfers = ctx.client.binaryFeature

  private def call(direction: String): BinaryCall =
    new BinaryCall(null, this, ctx, "", "direct", JMap.of(), direction, Filed("", null))
}
