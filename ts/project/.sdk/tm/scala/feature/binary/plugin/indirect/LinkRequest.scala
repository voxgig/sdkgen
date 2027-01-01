package SCALAPACKAGE.feature.binary

import java.net.URI
import java.time.{DateTimeException, Instant, LocalDate, LocalTime, ZoneOffset, ZonedDateTime}
import java.time.format.DateTimeFormatter
import java.time.temporal.TemporalAccessor
import java.util.{Date, LinkedHashMap, Locale, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.{Fetcher, MakeOptions, MakeRequest, Media, OptionUtility, Origin, Plain, PrepareHeaders, ResultBody, Transfer}

// When a link ends. `lasting` where it stated how long it lasts, not a time.
private[binary] final class LinkEnd(val at: Long, val lasting: Boolean) {
  def text: String = Media.timeText(at)
  def before(ms: Long): Boolean = at - System.currentTimeMillis() < ms
}

// The form that a link takes its file in: the fields it states, then the file.
private[binary] final class LinkForm(val fields: JMap[String, Object], val file: String)

// A place that a file moves to or from, and the request that answered it, where
// there was one. Its fact is what the model says of it: where in an answer each
// of its parts stands.
private[binary] final class Link(val url: URI, val from: URI, val fact: JMap[String, Object]) {
  var relative = false

  // That of a file's one request. An upload session's have their own.
  var method = ""
  var headers: JMap[String, Object] = new LinkedHashMap[String, Object]()
  var form: LinkForm = null

  // What the operation that ends a write takes from the link's answer.
  var completes: JMap[String, Object] = new LinkedHashMap[String, Object]()
  var digest: (String, String) = null
  var ends: LinkEnd = null
  var used = false
}

// A request at a link's URL: what it needs, how it goes out, and how it fails.
private[binary] object LinkRequest {

  // A number this large is a time, in milliseconds or seconds: a smaller one is
  // how long the link lasts.
  private val EpochMs = 1e12
  private val EpochS = 1e9

  // The furthest time from 1970 that every SDK of an API can hold, in milliseconds.
  private val Furthest = 8.64e15

  private val Count = "\\d+(?:\\.\\d+)?".r.pattern
  private val Iso = ("(\\d{4}-\\d\\d-\\d\\d)" +
    "(?:[Tt ](\\d\\d:\\d\\d(?::\\d\\d(?:\\.\\d+)?)?)\\s*(?:[Zz]|UTC|GMT|([+-]\\d\\d(?::?\\d\\d)?))?)?").r.pattern

  // The most of a time's text that Java reads: to the nanosecond.
  private val TimeLength = 18

  private val Prefix = "ProjectNameSDK: direct: "

  def mapOf(pairs: (String, Object)*): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    for ((name, value) <- pairs) out.put(name, value)
    out
  }

  def headerTexts(stated: Object): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    val named = Plain.nameMap(stated)
    if (named != null) named.forEach((name, value) =>
      if (value != null) out.put(name.toLowerCase(Locale.ROOT), Plain.headerText(name, value)))
    out
  }

  def parsed(url: Object): URI =
    try Fetcher.resolveLocation(null, String.valueOf(url))
    catch { case _: IllegalArgumentException => null }

  // When a link ends: at a time, one without an offset taken as UTC, or after
  // a number of seconds from now. Null where what is stated is neither, or is a
  // time that no date holds.
  def endOf(stated: Object): LinkEnd = {
    val text = stated match {
      case null => ""
      case zoned: ZonedDateTime => zoned.toOffsetDateTime.toString
      case time: TemporalAccessor => time.toString
      case other => Plain.wireText(other).trim
    }
    val count = if (Count.matcher(text).matches()) java.lang.Double.parseDouble(text) else Double.NaN
    val at = stated match {
      case date: Date => date.getTime.toDouble
      case _ if count.isNaN => timeOf(text)
      case _ => if (EpochMs <= count) count else 1000 * count
    }
    if (!stated.isInstanceOf[Date] && count < EpochS) {
      new LinkEnd(System.currentTimeMillis() + (1000 * count).toLong, true)
    }
    else if (at.isNaN || Furthest < Math.abs(at)) null
    else new LinkEnd(at.toLong, false)
  }

  // The milliseconds of a time's text, or no number where it is none.
  private def timeOf(text: String): Double =
    try {
      val iso = Iso.matcher(text)
      val instant =
        if (!iso.matches()) Instant.from(DateTimeFormatter.RFC_1123_DATE_TIME.parse(
          text.replaceFirst("^[A-Za-z]+,\\s*", "").replaceFirst("(?:UTC|Z)$", "GMT")))
        else {
          val time = if (iso.group(2) == null) "00:00" else iso.group(2).take(TimeLength)
          LocalDate.parse(iso.group(1)).atTime(LocalTime.parse(time))
            .toInstant(if (iso.group(3) == null) ZoneOffset.UTC else ZoneOffset.of(iso.group(3)))
        }
      instant.toEpochMilli.toDouble
    }
    catch { case _: DateTimeException => Double.NaN }

  def aborted(ctx: Context): SdkError = ctx.makeError("request_aborted", "request aborted")

  // What must hold before a request goes to a link's URL. `unfit` is what the
  // call itself has against the link.
  def admit(ctx: Context, link: Link, method: String, unfit: String): Unit = {
    Transfer.registerCapability(ctx, link.url)
    Transfer.registerStated(ctx, link.headers)
    Transfer.registerStated(ctx, if (link.form == null) null else link.form.fields)

    val refused = Transfer.linkRefusal(ctx, link.from, link.url)
    val why = if (refused == null) unfit else refused
    if (why != null) {
      throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: " + why + ".")
    }
    val allowed = OptionUtility.option(ctx, OptionUtility.DERIVED.allowmethod)
    // A HEAD asks for less than the GET does.
    if (!OptionUtility.allows(allowed, method) &&
        !("HEAD" == method && OptionUtility.allows(allowed, "GET"))) {
      throw ctx.makeError("spec_method_allow", "Method \"" + method + "\" not allowed by SDK option " +
        OptionUtility.path("allow.method") + " value: \"" + optionText(ctx, "allow.method") + "\"")
    }
    if (ctx.ctrl.cancelled) throw aborted(ctx)
  }

  private[binary] def optionText(ctx: Context, id: String): String =
    OptionUtility.listText(OptionUtility.option(ctx, OptionUtility.OPTION.get(id)))

  // Sends the request as direct() would to one of the API's origins, and bare to
  // any other.
  def ask(ctx: Context, link: Link, sent: JMap[String, Object]): Object = {
    val url = link.url.toString
    if (Origin.apiOrigin(ctx, url, link.fact)) own(ctx, link.url, sent) else Fetcher.bareRequest(ctx, url, sent)
  }

  private def own(ctx: Context, url: URI, asked: JMap[String, Object]): Object = {
    val utility = ctx.utility
    val transfer = asked.get("transfer").asInstanceOf[JMap[String, Object]]
    val stated = asked.get("headers").asInstanceOf[JMap[String, Object]]
    val path = url.getRawPath + (if (url.getRawQuery == null) "" else "?" + url.getRawQuery)

    val ctrl = mapOf("headers" -> ctx.ctrl.headers, "signal" -> ctx.ctrl.signal)
    val made = utility.makeContext(mapOf("opname" -> "direct", "ctrl" -> ctrl), ctx.client.getRootCtx())
    made.out.put("direct", mapOf("path" -> path, "headers" -> stated))

    val sent = utility.prepareHeaders(made)
    PrepareHeaders.dropHeaders(sent, Seq(BinarySessions.keyHeader(ctx)))
    if ("read" == transfer.get("direction") && Response.headerValue(sent, "accept").isEmpty) {
      sent.put("accept", if (ctx.transfer == null) null else ctx.transfer.get("media"))
    }
    made.spec = new Spec(mapOf("base" -> (url.getScheme + "://" + url.getRawAuthority), "path" -> path,
      "method" -> asked.get("method"), "headers" -> sent, "step" -> "start"))
    made.spec.followed = true
    utility.prepareAuth(made)

    val fetchdef = new LinkedHashMap[String, Object](utility.makeFetchDef(made))
    val headers = new LinkedHashMap[String, Object](fetchdef.get("headers").asInstanceOf[JMap[String, Object]])
    PrepareHeaders.dropHeaders(headers, stated.keySet.toArray(new Array[String](0)).toSeq)
    headers.putAll(stated)
    transfer.put("names", PrepareHeaders.ownNames(made))
    fetchdef.putAll(asked)
    fetchdef.put("headers", headers)
    utility.fetcher(ctx, String.valueOf(fetchdef.get("url")), fetchdef)
  }

  // A transport that does not know of the signal may answer all the same.
  def answered(ctx: Context, fetched: Object): Response = {
    if (ctx.ctrl.cancelled) {
      Fetcher.closeBody(fetched)
      throw aborted(ctx)
    }
    fetched match {
      case null => throw ctx.makeError("request_no_response", "response: undefined")
      case m: JMap[_, _] => new Response(m.asInstanceOf[JMap[String, Object]])
      case _ => throw ctx.makeError("request_invalid_response", "response: invalid type")
    }
  }

  // The call's result takes an answer without its body, which is the far end's.
  def noted(ctx: Context, link: Link, response: Response): Unit = {
    val status = java.lang.Integer.valueOf(response.status)
    Transfer.registerLocation(ctx, link.url.toString, mapOf("headers" -> response.headers))
    ctx.result.status = response.status
    ctx.result.statusText = response.statusText
    ctx.response = new Response(mapOf("status" -> status, "statusText" -> response.statusText,
      "headers" -> response.headers))
  }

  // The error for a far end's refusal, with its status and the start of its text.
  def failed(ctx: Context, response: Response, what: String, code: String): SdkError = {
    val err = ctx.makeError(code, what + " (" + ResultBody.answerDetail(ctx, response) + ").")
    err.status = response.status
    err
  }

  def directAllowed(root: Context): Unit =
    if (!OptionUtility.allows(OptionUtility.option(root, OptionUtility.DERIVED.allowop), "direct")) {
      throw new SdkError("direct_allow", Prefix + "operation not allowed by SDK option " +
        OptionUtility.path("allow.op") + " value: \"" + optionText(root, "allow.op") + "\"", null)
    }

  // Runs a call that is no operation, so that has no hooks, and gives its
  // failure as direct() does.
  def hookless(root: Context, ctrl: JMap[String, Object], transfer: JMap[String, Object])(run: Context => Unit): Unit = {
    val passed = if (ctrl == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](ctrl)
    passed.put("transfer", transfer)
    val ctx = root.utility.makeContext(mapOf("opname" -> "direct", "ctrl" -> passed), root)
    ctx.result = new Result(null)
    transfer.put("via", "link")
    try {
      run(ctx)
      ctx.result.ok = true
    }
    catch {
      case thrown: Exception =>
        val err = refusal(ctx, MakeRequest.abortError(ctx, thrown match {
          case e: RuntimeException => e
          case e => new RuntimeException(e.getMessage, e)
        }))
        ctx.ctrl.err = err
        if (java.lang.Boolean.FALSE != ctx.ctrl.throwing) throw err
    }
  }

  // One of this call's own: what was thrown may be the caller's.
  private def refusal(ctx: Context, thrown: RuntimeException): SdkError = {
    val met = thrown match {
      case e: SdkError => e
      case e => new SdkError("", if (e.getMessage == null) e.toString else e.getMessage, ctx)
    }
    val err = new SdkError(met.code, if (met.msg.startsWith(Prefix)) met.msg else Prefix + met.msg, ctx)
    err.status = ctx.result.status
    err.resume = ctx.utility.clean(ctx, met.resume)
    err.timeout = Helpers.toMapAny(ctx.utility.clean(ctx, met.timeout))
    err.setStackTrace(thrown.getStackTrace)
    val cleaned = ctx.utility.clean(ctx, err).asInstanceOf[SdkError]
    val cause = MakeOptions.callerCause(ctx, thrown)
    if (cause != null) cleaned.initCause(cause)
    cleaned
  }
}
