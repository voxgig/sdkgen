package KOTLINPACKAGE.utility

import java.io.InputStream
import java.io.PrintWriter
import java.io.Reader
import java.io.StringWriter
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.util.Base64
import java.util.Collections
import java.util.HexFormat
import java.util.IdentityHashMap

import KOTLINPACKAGE.core.BinarySource
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Entity
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Operation
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.Schema
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.utility.struct.Struct

// Everything that leaves the pipeline passes through clean; inside it data
// stays raw, so a hook can still read the header it must add to. See
// docs/explanation/secret-redaction.md.

private const val MAXDEPTH = 32

// How deep JSON inside JSON strings is read: each level that is written back
// doubles the backslashes inside it.
private const val MAXNEST = 8

private const val CIRCULAR = "[circular]"

// The key of what stands in for a body of bytes; its value is the kind.
private const val BINARY = "binary\$"

// An escape that can hide what a JSON string says from a search of the text.
private val ESCAPED = Regex("""\\["/u\\]""")

// An escape that the end of a text cuts short.
private val CUT = Regex("""(?i)\\(u[0-9a-f]{0,3})?\z""")

// Where a URL begins in a text, its scheme in any case: as it stands,
// percent-encoded or in base64. IGNORE_CASE would fold more than ASCII letters.
private val URL_START =
  Regex("(?i)https?(?:://|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl)")

// The search of a text for held links stays linear while no link holds more
// URLs than this.
private const val MOST_URLS = 8

// The letters that escape a character in a JSON string, and what each says.
private const val ESCAPES = "\"\\/bfnrt"
private const val CONTROLS = "\"\\/\b\u000C\n\r\t"

// The links that a call holds, in every form each travels in: the URLs sorted,
// each with the place of the longest other that it begins with, and the ones
// that name no host, which are told by standing alone.
internal class Links(val urls: List<String>, val inner: IntArray, val alone: Set<String>)

private val NO_LINKS = Links(listOf(), intArrayOf(), setOf())

// What stands in a text from one place to another, and what to write there.
private class Span(val from: Int, val to: Int, val clear: String)

// A live body of this call that is bytes, and its type. A response read as
// text does not say how many bytes it was, so it is not sized.
private class BinaryBody(val live: List<Any>, val type: String?, val sized: Boolean) {
  // The same object, or for a string an equal one.
  fun holds(v: Any): Boolean = live.any { it === v || (v is String && v == it) }
}

// The clean registry: built by makeOptions from the raw input, grown by
// cleanAdd for as long as the client lives (features register later).
class CleanConfig(
  val active: Boolean,
  val keys: MutableList<String>,
  values: List<String>,
  val mask: String,
  val hint: Int,
  val min: Int,
) {
  // Replaced under this object's lock and never changed: requests on other
  // threads clean while one registers.
  @Volatile
  var values: List<String> = values
    internal set

  // What one call holds beside the registry; see callConfig.
  internal var links: Links = NO_LINKS

  // The options map this sits in can itself be printed; the registry never is.
  override fun toString(): String = "CleanConfig(active=$active)"
}

private fun normkey(key: Any?): String {
  return key.toString().lowercase().replace("-", "").replace("_", "")
}

// The names a list of keys gives, each as a key is compared.
private fun cleanKeys(keys: Any?): MutableList<String> =
  cleanValues(keys).map { normkey(it) }.filter { "" != it }.toMutableList()

fun cleanValues(values: Any?): List<String> =
  if (values is List<*>) values.filterIsInstance<String>() else listOf()

private fun count(v: Any?, dflt: Int): Int {
  val n = (v as? Number)?.toDouble() ?: return dflt
  return if (n == Math.floor(n) && 0 <= n && n <= Int.MAX_VALUE) n.toInt() else dflt
}

/** Each clean setting's default: the table's where the spec holds a type, else the spec's. */
fun cleanDefaults(): Map<String, Any?> =
  listOf("active", "keys", "values", "mask", "hint", "min").associateWithTo(linkedMapOf()) { key ->
    val entry = Option.OPTION["clean.$key"]
    entry?.default ?: Option.walk(Schema.optspec, entry?.path ?: "clean.$key")
  }

fun makeCleanConfig(cleanopts: Any?): CleanConfig {
  val opts = Helpers.toMapAny(cleanopts) ?: linkedMapOf()
  return CleanConfig(
    active = false != opts["active"],
    keys = cleanKeys(opts["keys"]),
    values = listOf(),
    mask = (opts["mask"] as? String) ?: "[redacted]",
    hint = count(opts["hint"], 0),
    min = Math.max(1, count(opts["min"], 4)),
  )
}

// A context without a registry (makeError accepts a bare one) still masks by
// the defaults.
internal fun cleanConfig(ctx: Context?): CleanConfig {
  val cfg = ctx?.cleancfg
  if (cfg is CleanConfig) {
    return cfg
  }
  return makeCleanConfig(cleanDefaults())
}

// The client's registry, and what this call alone masks beside it.
private fun callConfig(ctx: Context?): CleanConfig {
  val cfg = cleanConfig(ctx)
  val own = own(ctx)
  val links = callLinks(ctx, cfg.min)
  if (own.isEmpty() && links === NO_LINKS) {
    return cfg
  }
  val call = CleanConfig(cfg.active, cfg.keys, longestFirst(cfg.values + own), cfg.mask, cfg.hint, cfg.min)
  call.links = links
  return call
}

@Suppress("UNCHECKED_CAST")
private fun own(ctx: Context?): List<String> = ctx?.out?.get("clean") as? List<String> ?: listOf()

// The links a call holds, for a copy of it: an attempt that outlives its
// deadline must not walk records its caller may change.
internal fun callLinks(ctx: Context): Links = callLinks(ctx, cleanConfig(ctx).min)

// The model says where a link may stand: its name need not tell a capability.
// None is registered, for a list holds many, and an entity keeps its own.
private fun callLinks(ctx: Context?, min: Int): Links {
  ctx?.links?.let { return it }
  val entity = ctx?.entity ?: return NO_LINKS
  val paths = Struct.getpath(ctx.config, listOf("entity", entity.name, "links")) as? List<*>
    ?: return NO_LINKS

  val met = hashSetOf<String>()
  val held = hashSetOf<String>()
  val alone = hashSetOf<String>()
  val add = { link: Any? ->
    if (link is String && min <= link.length && ('/' in link || '?' in link) && met.add(link)) {
      for (form in forms(link)) {
        val starts = urlStarts(form)
        (if (0 == starts.firstOrNull() && starts.size <= MOST_URLS) held else alone).add(form)
      }
    }
  }

  val fields = mutableListOf<List<String>>()
  for (path in paths.map { it.toString() }) {
    if (path.startsWith("header:")) {
      add(Response.headerValue(ctx.response?.headers, path.substring(7)))
    } else {
      fields.add(path.split("."))
    }
  }

  // The list grows as it is walked, and takes each map and list once.
  val nodes = mutableListOf<Any>()
  val walked = Collections.newSetFromMap(IdentityHashMap<Any, Boolean>())
  val walk = { v: Any? ->
    if (v != null && (v is Map<*, *> || v is Collection<*> || v is Array<*>) && walked.add(v)) {
      nodes.add(v)
    }
  }
  walk(entity.heldData())
  walk(ctx.reqdata)
  val result = ctx.result
  walk(result?.body)
  for (record in result?.resdata as? List<*> ?: listOf(result?.resdata)) {
    walk(if (record is Entity) record.heldData() else record)
  }
  var i = 0
  while (i < nodes.size) {
    when (val node = nodes[i++]) {
      is Map<*, *> -> {
        for (path in fields) {
          add(path.fold(node as Any?) { at, name -> Struct.getprop(at, name, null) })
        }
        node.values.forEach(walk)
      }
      is Collection<*> -> node.forEach(walk)
      is Array<*> -> node.forEach(walk)
    }
  }

  // An answer already read has its text on the response before a result is made.
  val type = Response.headerValue(ctx.response?.headers, "content-type")
  val read = if (Response.isBinaryResponse(ctx.point, type)) null else ctx.response?.body
  val text = result?.text ?: read
  // An event stream, or an answer that did not parse, has its fields there alone.
  if (text is String && (result?.body == null || Struct.getprop(result.body, Media.RAW_BODY, null) != null)) {
    fieldTexts(text, fields.map { it.last() }).forEach(add)
  }

  return if (held.isEmpty() && alone.isEmpty()) NO_LINKS else sortLinks(held, alone)
}

private fun sortLinks(held: Set<String>, alone: Set<String>): Links {
  val urls = held.sorted()
  val inner = IntArray(urls.size)
  for (i in urls.indices) {
    var at = i - 1
    while (-1 < at && !urls[i].startsWith(urls[at])) {
      at = inner[at]
    }
    inner[i] = at
  }
  return Links(urls, inner, alone)
}

// The longest URL held that a text goes on with from a place, or null. Each one
// that it does begins the last of them sorted before the text as well.
private fun linkAt(links: Links, text: String, from: Int): String? {
  val urls = links.urls
  var at = -1
  var end = urls.size
  while (at + 1 < end) {
    val mid = (at + 1 + end) ushr 1
    val url = urls[mid]
    val same = same(url, text, from)
    if (same == url.length || (from + same < text.length && url[same] < text[from + same])) {
      at = mid
    } else {
      end = mid
    }
  }
  val same = if (at < 0) 0 else same(urls[at], text, from)
  while (-1 < at && same < urls[at].length) {
    at = links.inner[at]
  }
  return urls.getOrNull(at)
}

// How much of a URL a text goes on with, compared where it stands: the rest of
// the text would be a copy.
private fun same(url: String, text: String, from: Int): Int {
  val end = minOf(url.length, text.length - from)
  var at = 0
  while (at < end && url[at] == text[from + at]) {
    at++
  }
  return at
}

// encodeURIComponent, byte for byte: URLEncoder differs on space and `~!'()*`.
private fun percentEncode(value: String): String {
  val out = StringBuilder()
  for (b in value.toByteArray(StandardCharsets.UTF_8)) {
    val c = b.toInt() and 0xff
    val ch = c.toChar()
    if ((ch in 'A'..'Z') || (ch in 'a'..'z') || (ch in '0'..'9') || "-_.!~*'()".indexOf(ch) >= 0) {
      out.append(ch)
    } else {
      out.append('%').append(String.format("%02X", c))
    }
  }
  return out.toString()
}

// The encoded forms a value travels in.
private fun forms(value: String): List<String> {
  val out = mutableListOf(value)
  fun add(s: String) {
    if ("" != s && !out.contains(s)) {
      out.add(s)
    }
  }
  try {
    add(Base64.getEncoder().encodeToString(value.toByteArray(StandardCharsets.UTF_8)))
  } catch (e: RuntimeException) {
  }
  try {
    add(percentEncode(value))
  } catch (e: RuntimeException) {
  }
  add(between(quote(value)))
  return out
}

// Longest first, so a prefix of one value cannot break another.
private fun longestFirst(values: List<String>): List<String> = values.sortedByDescending { it.length }

private fun register(held: List<String>, min: Int, value: Any?): List<String> {
  if (value !is String || value.length < min) {
    return held
  }
  val met = forms(value).filter { min <= it.length && it !in held }
  return if (met.isEmpty()) held else longestFirst(held + met)
}

internal fun registerValue(cfg: CleanConfig, value: Any?) {
  synchronized(cfg) {
    cfg.values = register(cfg.values, cfg.min, value)
  }
}

fun cleanAdd(ctx: Context, value: Any?) {
  registerValue(cleanConfig(ctx), value)
}

// For a value that is a secret of this call alone, which ends with it: a client
// that kept each would hold and search more with every download. The list is
// made anew, since an attempt under a timeout has a copy of `out`.
fun cleanAddCall(ctx: Context, value: Any?) {
  ctx.out["clean"] = register(own(ctx), cleanConfig(ctx).min, value)
}

// Every scalar under a sensitive name in the options, at any depth and of any
// shape: a credential mistyped as a map or a number is still one, and a
// message can quote it. A key under `feature` names a feature, not a field,
// so a feature called secrets does not make its settings secret.
// The test feature's entity data holds no credential, and nor do rbac's
// rules, keyed by entity and operation names.
internal fun registerSensitive(cfg: CleanConfig, opts: Map<String, Any?>) {
  val seen = mutableListOf<Any>()
  for ((k, v) in opts) {
    val under = sensitiveKey(cfg, k)
    when {
      "feature" == k && v is Map<*, *> -> for ((name, fopts) in v) {
        addSensitive(cfg, plainSettings(fopts, name?.toString()), under, 2, seen)
      }
      "feature" == k && v is List<*> -> for (fopts in v) {
        addSensitive(cfg, plainSettings(fopts, (fopts as? Map<*, *>)?.get("name") as? String), under, 2, seen)
      }
      else -> addSensitive(cfg, v, under, 1, seen)
    }
  }
}

// A credential by its record: every scalar it holds, whatever its key.
internal fun addSecret(cfg: CleanConfig, value: Any?) {
  addSensitive(cfg, value, true, 0, mutableListOf())
}

private fun plainSettings(block: Any?, name: String?): Any? =
  if (block is Map<*, *>) block.filterKeys { it != "entity" && !("rbac" == name && it == "rules") }
  else block

private fun addSensitive(cfg: CleanConfig, v: Any?, under: Boolean, depth: Int, seen: MutableList<Any>) {
  if (v == null || MAXDEPTH <= depth) {
    return
  }
  if (v is String || v is Number) {
    if (under) {
      for (text in listOf(v.toString(), Struct.stringify(v), wireText(v))) registerValue(cfg, text)
    }
    return
  }
  if (seen.any { it === v }) {
    return
  }
  seen.add(v)
  when (v) {
    is Map<*, *> -> for ((k, item) in v) {
      addSensitive(cfg, item, under || sensitiveKey(cfg, k), depth + 1, seen)
    }
    is Collection<*> -> for (item in v) {
      addSensitive(cfg, item, under, depth + 1, seen)
    }
    is Array<*> -> for (item in v) {
      addSensitive(cfg, item, under, depth + 1, seen)
    }
  }
}

private fun maskValue(cfg: CleanConfig, value: String): String {
  if (0 < cfg.hint && value.length > 2 * cfg.hint) {
    return cfg.mask + value.substring(value.length - cfg.hint)
  }
  return cfg.mask
}

private fun cleanString(cfg: CleanConfig, text: String, nest: Int = 0): String {
  if (text in cfg.links.alone) {
    return maskValue(cfg, text)
  }
  val spans = fieldSpans(cfg, text, nest)
  if (cfg.links.urls.isNotEmpty()) {
    spans.addAll(linkSpans(cfg, text))
  }
  var out = maskSpans(cfg, text, spans)
  for (value in cfg.values) {
    if (out.contains(value)) {
      out = out.replace(value, maskValue(cfg, value))
    }
  }
  return out
}

// The secrets of a text are masked at once: a mask could hide a name or a link
// from the next search. A registered value that holds a field, as a key file
// does, is masked whole.
private fun maskSpans(cfg: CleanConfig, text: String, spans: MutableList<Span>): String {
  if (spans.isEmpty()) {
    return text
  }

  for (value in cfg.values) {
    var from = text.indexOf(value)
    while (-1 < from) {
      spans.add(Span(from, from + value.length, maskValue(cfg, value)))
      from = text.indexOf(value, from + value.length)
    }
  }

  val out = StringBuilder()
  var last = Span(0, 0, "")
  for (span in spans.sortedWith(compareBy<Span> { it.from }.thenByDescending { it.to })) {
    if (last.to <= span.from) {
      out.append(last.clear).append(text, last.to, span.from)
      last = span
    } else if (last.to < span.to) {
      last = Span(last.from, span.to, cfg.mask)
    }
  }
  return out.append(last.clear).append(text, last.to, text.length).toString()
}

private fun urlStarts(text: String): List<Int> {
  val starts = mutableListOf<Int>()
  var at = 0
  while (at < text.length) {
    val start = if (mayStart(text, at)) URL_START.matchAt(text, at) else null
    if (start != null) starts.add(at)
    at = if (start == null) at + 1 else start.range.last + 1
  }
  return starts
}

private fun linkSpans(cfg: CleanConfig, text: String): List<Span> =
  urlStarts(text).mapNotNull { at ->
    linkAt(cfg.links, text, at)?.let { Span(at, at + it.length, maskValue(cfg, it)) }
  }

// Whether the letters at a place can begin a URL: to try the pattern at every
// place would take half the time of a clean.
private fun mayStart(text: String, at: Int): Boolean {
  val next = if (at + 1 < text.length) text[at + 1] else ' '
  return when (text[at]) {
    'h', 'H' -> 't' == next || 'T' == next
    'a', 'A', 's', 'S' -> 'h' == next || 'H' == next || 'f' == next || 'F' == next
    else -> false
  }
}

// JSON inside a text: what stands under a sensitive name, and each string that
// holds JSON or a link in turn. A text need not begin where a string does, so
// each quote may open one: every second quote belongs to the same reading,
// which masks a value within another once.
private fun fieldSpans(cfg: CleanConfig, text: String, nest: Int): MutableList<Span> {
  val spans = mutableListOf<Span>()
  val named = hashMapOf<String, Boolean>()
  val alone = cfg.links.alone
  val masked = intArrayOf(0, 0)
  var reading = 0
  var at = text.indexOf('"')
  while (-1 < at) {
    val next = stringEnd(text, at)
    val token = text.substring(at, next)
    val from = fieldValue(text, next)
    if (masked[reading] <= from && named.getOrPut(token) { sensitiveKey(cfg, unquote(token)) }) {
      val to = valueEnd(text, from)
      masked[reading] = to
      val value = text.substring(from, to)
      if ("" != value && "null" != value) {
        val held = unquote(value)
        spans.add(Span(from, to, quote(if (held == null) cfg.mask else maskValue(cfg, held))))
      }
    }
    val held = if (ESCAPED.containsMatchIn(token)) unquoteCut(token) else null
    val clear = held?.let { if (nest < MAXNEST) cleanString(cfg, it, nest + 1) else cfg.mask }
    if (clear != null && held != clear) {
      spans.add(Span(at, next, quote(clear)))
    }
    val link = if (alone.isEmpty()) "" else between(token)
    if (link in alone) {
      spans.add(Span(at + 1, at + 1 + link.length, maskValue(cfg, link)))
    }
    reading = 1 - reading
    at = text.indexOf('"', maxOf(at + 1, next - 1))
  }
  return spans
}

// Where the value of a JSON field begins, for a name that ends at `end`; -1
// where no value follows it.
private fun fieldValue(text: String, end: Int): Int {
  val colon = pastSpace(text, end)
  return if (':' == text.getOrNull(colon)) pastSpace(text, colon + 1) else -1
}

// What a text states, as JSON does, for each field of these names, however it
// spells them.
private fun fieldTexts(text: String, names: List<String>): List<String?> {
  val out = mutableListOf<String?>()
  var at = text.indexOf('"')
  while (-1 < at) {
    val next = stringEnd(text, at)
    val from = fieldValue(text, next)
    if ('"' == text.getOrNull(from) && unquote(text.substring(at, next)) in names) {
      out.add(unquoteCut(text.substring(from, stringEnd(text, from))))
    }
    at = text.indexOf('"', maxOf(at + 1, next - 1))
  }
  return out
}

private fun pastSpace(text: String, at: Int): Int {
  var past = at
  while (past < text.length && text[past] <= ' ') {
    past++
  }
  return past
}

// Past the JSON string that begins at `at`.
private fun stringEnd(text: String, at: Int): Int {
  var i = at + 1
  while (i < text.length) {
    val c = text[i++]
    if ('"' == c) {
      return i
    }
    if ('\\' == c) {
      i++
    }
  }
  return text.length
}

// Past the JSON value that begins at `at`, a list or a map whole.
private fun valueEnd(text: String, at: Int): Int {
  var depth = 0
  var i = at
  while (i < text.length) {
    val c = text[i]
    if ('"' == c) {
      i = stringEnd(text, i)
      if (0 == depth) {
        return i
      }
      continue
    }
    if ('{' == c || '[' == c) {
      depth++
    } else if ('}' == c || ']' == c) {
      if (0 == depth) {
        return i
      }
      if (0 == --depth) {
        return i + 1
      }
    } else if (0 == depth && (',' == c || c <= ' ')) {
      return i
    }
    i++
  }
  return text.length
}

// What a JSON string says; null where the text is no whole one. The SDK's own
// reader takes escapes that JSON has not.
private fun unquote(token: String): String? {
  val end = token.length - 1
  if (end < 1 || '"' != token[0] || '"' != token[end]) {
    return null
  }
  if ('\\' !in token) {
    return token.substring(1, end)
  }
  val out = StringBuilder(end)
  var i = 1
  while (i < end) {
    val c = token[i++]
    if (c < ' ' || '"' == c) {
      return null
    }
    if ('\\' != c) {
      out.append(c)
      continue
    }
    val escape = if (i < end) token[i++] else return null
    val at = ESCAPES.indexOf(escape)
    if (-1 < at) {
      out.append(CONTROLS[at])
      continue
    }
    val code = if ('u' == escape) escapedCode(token, i) else -1
    if (code < 0) {
      return null
    }
    out.append(code.toChar())
    i += 4
  }
  return out.toString()
}

// The code that the hex digits at `at` stand for; -1 where the string ends, or
// another character stands, before the fourth.
private fun escapedCode(token: String, at: Int): Int {
  var code = 0
  for (i in at until at + 4) {
    if (!HexFormat.isHexDigit(token[i].code)) {
      return -1
    }
    code = 16 * code + HexFormat.fromHexDigit(token[i].code)
  }
  return code
}

// As JSON.stringify writes a string, which Struct.jsonify does but for half of a
// surrogate pair.
private fun quote(text: String): String {
  val out = StringBuilder()
  Struct.jsonify(text).codePoints().forEach { c ->
    if (c in 0xD800..0xDFFF) out.append("\\u").append(Integer.toHexString(c)) else out.appendCodePoint(c)
  }
  return out.toString()
}

// What stands between a string's quotes, the last of which a cut text lacks.
private fun between(token: String): String = token.drop(1).removeSuffix("\"")

// As unquote, for a string that may run past the end of its text.
private fun unquoteCut(token: String): String? =
  unquote(token) ?: unquote(token + '"') ?: unquote(CUT.replaceFirst(token, "") + '"')

private fun sensitiveKey(cfg: CleanConfig, key: Any?): Boolean {
  if (key == null || key is Number) {
    return false
  }
  val nk = normkey(key)
  for (k in cfg.keys) {
    if (nk.contains(k)) {
      return true
    }
  }
  return false
}

private val DROP = Any()

private fun isfunc(v: Any): Boolean {
  if (v is Function<*>) {
    return true
  }
  val cls = v.javaClass
  return cls.isSynthetic || cls.interfaces.any { it.name.startsWith("java.util.function.") }
}

private fun stackOf(err: Throwable): String {
  val sw = StringWriter()
  err.printStackTrace(PrintWriter(sw))
  return sw.toString()
}

// The UTF-8 length a string is sent with, counted rather than encoded.
private fun utf8Length(text: String): Int {
  var n = 0
  var i = 0
  while (i < text.length) {
    val c = text[i]
    if (c.code < 0x80) {
      n += 1
    } else if (c.code < 0x800) {
      n += 2
    } else if (!c.isSurrogate()) {
      n += 3
    } else if (c.isHighSurrogate() && i + 1 < text.length && text[i + 1].isLowSurrogate()) {
      n += 4
      i++
    } else {
      // An unpaired half is sent as one replacement byte.
      n += 1
    }
    i++
  }
  return n
}

// The request body of a point the model marks binary, and a response body
// that is bytes. A string shorter than the registry accepts is not told from
// ordinary text.
private fun binaryBodies(ctx: Context?, cfg: CleanConfig): List<BinaryBody> {
  val known = { v: Any? -> v != null && (v !is String || cfg.min <= v.length) }
  val bodies = mutableListOf<BinaryBody>()

  val body = Struct.getprop(ctx?.point, "body", null)
  if ("raw" == Struct.getprop(body, "kind", null) && true == Struct.getprop(body, "binary", null)) {
    val raw = ctx?.sources?.get(Media.RAW_BODY) ?: ctx?.reqdata?.get(Media.RAW_BODY)
    bodies.add(BinaryBody(
      listOf(ctx?.spec?.body, raw, (raw as? BinarySource)?.data).filter(known).filterNotNull(),
      Struct.getprop(body, "media", null) as? String, true))
  }

  // An encoded multipart body, and a form body that carries a file.
  val kind = Struct.getprop(body, "kind", null)
  val files = (Struct.getprop(body, "fields", null) as? List<*>)
    ?.any { true == Struct.getprop(it, "binary", null) } ?: false
  if ("multipart" == kind || ("form" == kind && files)) {
    bodies.add(BinaryBody(listOf(ctx?.spec?.body).filter(known).filterNotNull(),
      Response.headerValue(ctx?.spec?.headers, "content-type").ifEmpty { null }, true))
  }

  val response = ctx?.response
  val type = Response.headerValue(response?.headers, "content-type")
  if (response != null && (untakenLink(ctx) || Response.isBinaryResponse(ctx?.point, type))) {
    bodies.add(BinaryBody(listOf(response.body, ctx?.result?.text).filter(known).filterNotNull(),
      type.ifEmpty { null }, false))
  }

  return bodies.filter { it.live.isNotEmpty() }
}

// What a link states for itself is secret, so its answer's text is not shown
// until it is taken.
private fun untakenLink(ctx: Context?): Boolean =
  ctx?.transfer?.get("answered") is Function1<*, *> && ctx.result?.body == null

// Bytes are described, never copied (ADR-006): the kind, and the size and
// media type where they are known. A string is bytes only as a live body.
// Null for a value that is not bytes.
private fun describeBinary(v: Any, bins: List<BinaryBody>): MutableMap<String, Any?>? {
  val bin = bins.firstOrNull { it.holds(v) }
  val desc = linkedMapOf<String, Any?>()

  when (v) {
    is String -> {
      if (bin == null) {
        return null
      }
      desc[BINARY] = "bytes"
      if (bin.sized) {
        desc["size"] = utf8Length(v)
      }
    }
    is ByteArray -> {
      desc[BINARY] = "bytes"
      desc["size"] = v.size
    }
    is ByteBuffer -> {
      desc[BINARY] = "bytes"
      desc["size"] = v.remaining()
    }
    is InputStream, is Reader -> desc[BINARY] = "stream"
    else -> return null
  }

  val type = bin?.type
  if (type != null) {
    desc["type"] = type
  }
  return desc
}

// The SDK's own objects have no serialisation hook, so this is the record
// each one leaves as. The context stays raw on the error and is not here.
private fun record(v: Any): MutableMap<String, Any?> {
  val out = linkedMapOf<String, Any?>()
  when (v) {
    is Throwable -> {
      out["message"] = v.message ?: ""
      out["stack"] = stackOf(v)
      if (v is SdkError) {
        out["sdk"] = v.sdk
        out["code"] = v.code
        out["status"] = v.status
        out["result"] = v.result
        out["spec"] = v.spec
      }
    }
    is Spec -> {
      out["method"] = v.method
      out["base"] = v.base
      out["prefix"] = v.prefix
      out["suffix"] = v.suffix
      out["path"] = v.path
      out["url"] = v.url
      out["params"] = v.params
      out["query"] = v.query
      out["headers"] = v.headers
      out["body"] = v.body
      out["step"] = v.step
    }
    is Result -> {
      out["ok"] = v.ok
      out["status"] = v.status
      out["statusText"] = v.statusText
      out["headers"] = v.headers
      out["body"] = v.body
      out["text"] = v.text
      out["resdata"] = v.resdata
      out["resmatch"] = v.resmatch
      out["err"] = v.err
      out["paging"] = v.paging
    }
    is Response -> {
      out["status"] = v.status
      out["statusText"] = v.statusText
      out["headers"] = v.headers
      out["body"] = v.body
      out["err"] = v.err
    }
    is Operation -> {
      out["entity"] = v.entity
      out["name"] = v.name
      out["input"] = v.input
    }
    is Context -> {
      out["id"] = v.id
      out["op"] = v.op
      out["spec"] = v.spec
      out["entity"] = v.entity
      out["result"] = v.result
      out["response"] = v.response
      out["meta"] = v.meta
    }
    is Entity -> {
      out["name"] = v.name
      out["data"] = try { v.data() } catch (e: RuntimeException) { null }
    }
  }
  return out
}

// A masked plain-data copy: functions dropped, cycles cut, and nothing
// shared with the live value, whose spec must stay raw.
@Suppress("UNCHECKED_CAST")
private fun snapshot(
  cfg: CleanConfig, bin: List<BinaryBody>, v: Any?, key: Any?, depth: Int, seen: MutableList<Any>,
): Any? {
  if (v == null || v === Struct.UNDEF) {
    return v
  }

  if (v is String) {
    if (sensitiveKey(cfg, key)) {
      return maskValue(cfg, v)
    }
    return describeBinary(v, bin) ?: cleanString(cfg, v)
  }

  if (isfunc(v)) {
    return DROP
  }

  if (v is Number || v is Boolean || v is Char) {
    return if (sensitiveKey(cfg, key)) cfg.mask else v
  }

  if (MAXDEPTH <= depth || seen.any { it === v }) {
    return CIRCULAR
  }

  if (sensitiveKey(cfg, key)) {
    return cfg.mask
  }

  if (v is BinarySourceBase) {
    return v.describe()
  }
  if (v is BodyPlan) {
    return v.describe()
  }

  val desc = describeBinary(v, bin)
  if (desc != null) {
    return desc
  }

  seen.add(v)
  try {
    return when (v) {
      is List<*> -> {
        val out = mutableListOf<Any?>()
        v.forEachIndexed { i, item ->
          val s = snapshot(cfg, bin, item, i, depth + 1, seen)
          if (s !== DROP) {
            out.add(s)
          }
        }
        out
      }
      is Map<*, *> -> plain(cfg, bin, v, depth, seen)
      is Throwable, is Spec, is Result, is Response, is Operation, is Context, is Entity ->
        plain(cfg, bin, record(v), depth, seen)
      else -> cleanString(cfg, v.toString())
    }
  } finally {
    seen.removeAt(seen.size - 1)
  }
}

private fun plain(
  cfg: CleanConfig, bin: List<BinaryBody>, v: Map<*, *>, depth: Int, seen: MutableList<Any>,
): MutableMap<String, Any?> {
  val out = linkedMapOf<String, Any?>()
  for ((k, item) in v) {
    val s = snapshot(cfg, bin, item, k, depth + 1, seen)
    if (s !== DROP) {
      out[cleanName(cfg, out, k.toString())] = s
    }
  }
  return out
}

// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
private fun cleanName(cfg: CleanConfig, out: Map<String, Any?>, key: String): String {
  val name = cleanString(cfg, key)
  if (name == key || !out.containsKey(name)) {
    return name
  }
  var i = 1
  while (out.containsKey(name + "#" + i)) {
    i++
  }
  return name + "#" + i
}

// With no context there is no operation's body to name: bytes go by type alone.
internal fun cleanWith(cfg: CleanConfig, value: Any?, ctx: Context? = null): Any? {
  if (!cfg.active) {
    return value
  }

  if (value is String) {
    return cleanString(cfg, value)
  }

  val bin = binaryBodies(ctx, cfg)

  // An SdkError is cleaned in place, since it is about to be thrown.
  if (value is SdkError) {
    value.msg = cleanString(cfg, value.msg)
    value.code = cleanString(cfg, value.code)
    value.result = snapshot(cfg, bin, value.result, "result", 1, mutableListOf())
    value.spec = snapshot(cfg, bin, value.spec, "spec", 1, mutableListOf())
    return value
  }

  // A foreign exception's message cannot be rewritten, so it is replaced by
  // an SdkError with the cleaned message and the original frames; the
  // original is not attached, as a printed stack trace would show it.
  if (value is Throwable) {
    val out = SdkError("", cleanString(cfg, value.message ?: value.toString()), null)
    out.stackTrace = value.stackTrace
    return out
  }

  val out = snapshot(cfg, bin, value, null, 0, mutableListOf())
  return if (out === DROP) null else out
}

fun clean(ctx: Context, value: Any?): Any? =
  if (cleanConfig(ctx).active) cleanWith(callConfig(ctx), value, ctx) else value

fun cleanKey(ctx: Context, key: Any?): Boolean {
  return sensitiveKey(cleanConfig(ctx), key)
}

// Whether a named value is a secret: by its name, or by what it holds.
// Answered with clean off too: a redirect asks, not a diagnostic.
fun cleanSecret(ctx: Context?, key: Any?, value: Any?): Boolean {
  val cfg = callConfig(ctx)
  return sensitiveKey(cfg, key) || (value is String && value != cleanString(cfg, value))
}
