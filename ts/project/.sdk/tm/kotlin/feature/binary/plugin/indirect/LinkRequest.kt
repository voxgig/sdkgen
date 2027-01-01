@file:Suppress("UNCHECKED_CAST")

package KOTLINPACKAGE.feature.binary.plugin.indirect

import java.net.URI
import java.time.DateTimeException
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.TemporalAccessor
import java.util.Date

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.feature.binary.BinarySessions
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.ResultBody
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.abortError
import KOTLINPACKAGE.utility.apiOrigin
import KOTLINPACKAGE.utility.bareRequest
import KOTLINPACKAGE.utility.callerCause
import KOTLINPACKAGE.utility.dropHeaders
import KOTLINPACKAGE.utility.headerText
import KOTLINPACKAGE.utility.nameMap
import KOTLINPACKAGE.utility.ownNames
import KOTLINPACKAGE.utility.release
import KOTLINPACKAGE.utility.resolveLocation
import KOTLINPACKAGE.utility.wireText

// A request at a link's URL: what it needs, how it goes out, and how it fails.

// A number this large is a time, in milliseconds or seconds: a smaller one is
// how long the link lasts.
private const val EPOCH_MS = 1e12
private const val EPOCH_S = 1e9

// The furthest time from 1970 that every SDK of an API can hold, in milliseconds.
private const val FURTHEST = 8.64e15

private val COUNT = Regex("\\d+(?:\\.\\d+)?")
private val ISO = Regex("(\\d{4}-\\d\\d-\\d\\d)" +
  "(?:[Tt ](\\d\\d:\\d\\d(?::\\d\\d(?:\\.\\d+)?)?)\\s*(?:[Zz]|UTC|GMT|([+-]\\d\\d(?::?\\d\\d)?))?)?")
private val WEEKDAY = Regex("^[A-Za-z]+,\\s*")

// The most of a time's text that Java reads: to the nanosecond.
private const val TIME_LENGTH = 18

private const val PREFIX = "ProjectNameSDK: direct: "

/** When a link ends. `lasting` where it stated how long it lasts, not a time. */
internal class End(val at: Long, val lasting: Boolean) {
  val text: String get() = Media.timeText(this.at)

  fun before(ms: Long): Boolean = this.at - System.currentTimeMillis() < ms
}

/** The form that a link takes its file in: the fields it states, then the file. */
internal class Form(val fields: Map<String, Any?>, val file: String)

/**
 * A place that a file moves to or from, and the request that answered it, where
 * there was one. Its fact is what the model says of it: where in an answer each
 * of its parts stands.
 */
internal class Link(val url: URI, val from: URI?, val fact: Map<String, Any?>) {
  var relative = false

  // That of a file's one request. An upload session's have their own.
  var method = ""
  var headers: MutableMap<String, Any?> = linkedMapOf()
  var form: Form? = null

  // What the operation that ends a write takes from the link's answer.
  var completes: Map<String, Any?> = mapOf()
  var digest: Pair<String, String?>? = null
  var ends: End? = null
  var used = false
}

internal fun headerTexts(given: Any?): MutableMap<String, Any?> {
  val out = linkedMapOf<String, Any?>()
  nameMap(given)?.forEach { (name, value) ->
    if (value != null) out[name.lowercase()] = headerText(name, value)
  }
  return out
}

internal fun parsed(url: Any?): URI? = try {
  resolveLocation(null, url.toString())
} catch (err: IllegalArgumentException) {
  null
}

// When a link ends: at a time, one without an offset taken as UTC, or after
// a number of seconds from now. Null where what is stated is neither, or is a
// time that no date holds.
internal fun endOf(stated: Any?): End? {
  val given = if (stated is ZonedDateTime) stated.toOffsetDateTime() else stated
  val text = when (given) {
    null -> ""
    is TemporalAccessor -> given.toString()
    else -> wireText(given).trim()
  }
  val at = if (given is Date) given.time.toDouble()
  else if (COUNT.matches(text)) {
    val count = text.toDouble()
    if (count < EPOCH_S) return End(System.currentTimeMillis() + (1000 * count).toLong(), true)
    if (EPOCH_MS <= count) count else 1000 * count
  } else timeOf(text)
  return if (at == null || FURTHEST < Math.abs(at)) null else End(at.toLong(), false)
}

private fun timeOf(text: String): Double? = try {
  val iso = ISO.matchEntire(text)?.groups
  val instant = if (iso == null) {
    val dated = text.replaceFirst(WEEKDAY, "").replaceFirst(Regex("(?:UTC|Z)$"), "GMT")
    Instant.from(DateTimeFormatter.RFC_1123_DATE_TIME.parse(dated))
  } else LocalDate.parse(iso[1]!!.value)
    .atTime(LocalTime.parse((iso[2]?.value ?: "00:00").take(TIME_LENGTH)))
    .toInstant(iso[3]?.let { ZoneOffset.of(it.value) } ?: ZoneOffset.UTC)
  instant.toEpochMilli().toDouble()
} catch (err: DateTimeException) {
  null
}

internal fun aborted(ctx: Context): SdkError = ctx.makeError("request_aborted", "request aborted")

// What must hold before a request goes to a link's URL. `unfit` is what the
// call itself has against the link.
internal fun admit(ctx: Context, link: Link, method: String, unfit: String?) {
  Transfer.registerCapability(ctx, link.url)
  Transfer.registerStated(ctx, link.headers)
  Transfer.registerStated(ctx, link.form?.fields)

  (Transfer.linkRefusal(ctx, link.from, link.url) ?: unfit)?.let {
    throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: $it.")
  }
  val allowed = Option.option(ctx, Option.DERIVED.allowmethod)
  // A HEAD asks for less than the GET does.
  if (!Option.allows(allowed, method) && !("HEAD" == method && Option.allows(allowed, "GET"))) {
    throw ctx.makeError("spec_method_allow", "Method \"" + method + "\" not allowed by SDK option " +
      Option.path("allow.method") + " value: \"" +
      Option.listText(Option.option(ctx, Option.OPTION["allow.method"])) + "\"")
  }
  if (ctx.ctrl.cancelled) throw aborted(ctx)
}

// Sends the request as direct() would to one of the API's origins, and bare to
// any other.
internal fun ask(ctx: Context, link: Link, given: Map<String, Any?>): Any? {
  val url = link.url.toString()
  return if (apiOrigin(ctx, url, link.fact)) own(ctx, link.url, given) else bareRequest(ctx, url, given)
}

private fun own(ctx: Context, url: URI, given: Map<String, Any?>): Any? {
  val utility = ctx.utility!!
  val transfer = given["transfer"] as MutableMap<String, Any?>
  val stated = given["headers"] as Map<String, Any?>
  val path = url.rawPath + (url.rawQuery?.let { "?$it" } ?: "")

  val ctrl = linkedMapOf<String, Any?>("headers" to ctx.ctrl.headers, "signal" to ctx.ctrl.signal)
  val made = utility.makeContext(linkedMapOf("opname" to "direct", "ctrl" to ctrl),
    ctx.client!!.getRootCtx())
  made.out["direct"] = linkedMapOf("path" to path, "headers" to stated)

  val sent = utility.prepareHeaders(made)
  dropHeaders(sent, listOf(BinarySessions.keyHeader(ctx)))
  if ("read" == transfer["direction"] && Response.headerValue(sent, "accept").isEmpty()) {
    sent["accept"] = ctx.transfer?.get("media")
  }
  made.spec = Spec(linkedMapOf("base" to url.scheme + "://" + url.rawAuthority, "path" to path,
    "method" to given["method"], "headers" to sent, "step" to "start")).also { it.followed = true }
  utility.prepareAuth(made)

  val def = LinkedHashMap(utility.makeFetchDef(made))
  val headers = LinkedHashMap(def["headers"] as Map<String, Any?>)
  dropHeaders(headers, stated.keys)
  headers.putAll(stated)
  transfer["names"] = ownNames(made)
  def.putAll(given)
  def["headers"] = headers
  return utility.fetcher(ctx, def["url"].toString(), def)
}

// A transport that does not know of the signal may answer all the same.
internal fun answered(ctx: Context, fetched: Any?): Response {
  if (ctx.ctrl.cancelled) {
    release(fetched)
    throw aborted(ctx)
  }
  if (fetched == null) throw ctx.makeError("request_no_response", "response: undefined")
  return Response(fetched as? Map<String, Any?>
    ?: throw ctx.makeError("request_invalid_response", "response: invalid type"))
}

// The call's result takes an answer without its body, which is the far end's.
internal fun noted(ctx: Context, link: Link, response: Response) {
  Transfer.registerLocation(ctx, link.url.toString(), mapOf("headers" to response.headers))
  ctx.result!!.status = response.status
  ctx.result!!.statusText = response.statusText
  ctx.response = Response(linkedMapOf("status" to response.status,
    "statusText" to response.statusText, "headers" to response.headers))
}

// The error for a far end's refusal, with its status and the start of its text.
internal fun failed(ctx: Context, response: Response, what: String, code: String): SdkError =
  ctx.makeError(code, what + " (" + ResultBody.answerDetail(ctx, response) + ").")
    .also { it.status = response.status }

internal fun directAllowed(root: Context) {
  if (!Option.allows(Option.option(root, Option.DERIVED.allowop), "direct")) {
    throw SdkError("direct_allow", PREFIX + "operation not allowed by SDK option " +
      Option.path("allow.op") + " value: \"" +
      Option.listText(Option.option(root, Option.OPTION["allow.op"])) + "\"", null)
  }
}

// Runs a call that is no operation, so that has no hooks, and gives its
// failure as direct() does.
internal fun hookless(root: Context, ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>,
  run: (Context) -> Unit) {
  val passed = LinkedHashMap<String, Any?>(ctrl ?: mapOf())
  passed["transfer"] = transfer
  val ctx = root.utility!!.makeContext(linkedMapOf("opname" to "direct", "ctrl" to passed), root)
  ctx.result = Result(null)
  transfer["via"] = "link"
  try {
    run(ctx)
    ctx.result!!.ok = true
  } catch (thrown: Exception) {
    val err = refusal(ctx, abortError(ctx, thrown as? RuntimeException
      ?: RuntimeException(thrown.message, thrown)))
    ctx.ctrl.err = err
    if (false != ctx.ctrl.throwing) throw err
  }
}

// One of this call's own: what was thrown may be the caller's.
private fun refusal(ctx: Context, thrown: RuntimeException): SdkError {
  val met = thrown as? SdkError ?: SdkError("", thrown.message ?: thrown.toString(), ctx)
  val err = SdkError(met.code, if (met.msg.startsWith(PREFIX)) met.msg else PREFIX + met.msg, ctx)
  val utility = ctx.utility!!
  err.status = ctx.result!!.status
  err.resume = utility.clean(ctx, met.resume)
  err.timeout = utility.clean(ctx, met.timeout)
  err.stackTrace = thrown.stackTrace
  val cleaned = utility.clean(ctx, err) as SdkError
  callerCause(ctx, thrown)?.let { cleaned.initCause(it) }
  return cleaned
}
