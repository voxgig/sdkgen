package SCALAPACKAGE.utility

import java.io.{InputStream, PrintWriter, Reader, StringWriter}
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, Base64, Collections, HashMap, HashSet, HexFormat, IdentityHashMap, LinkedHashMap,
  List => JList, Map => JMap, Set => JSet}
import java.util.regex.Pattern
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

object MakeContext {
  def makeContext(ctxmap: JMap[String, Object], basectx: Context): Context =
    new Context(ctxmap, basectx)
}

// The links that a call holds, in every form each travels in: the URLs sorted,
// each with the place of the longest other that it begins with, and the ones
// that name no host, which are told by standing alone.
final class Links private[utility] (private[utility] val urls: Array[String],
  private[utility] val inner: Array[Int], private[utility] val alone: JSet[String])

// The derived clean block: built by makeOptions from the raw input, grown by
// cleanAdd for as long as the client lives (features register later).
final class CleanConfig(
  val active: Boolean,
  @volatile var keys: List[String],
  // Replaced under this object's lock: requests on other threads clean while
  // one registers.
  @volatile var values: List[String],
  val mask: String,
  val hint: Int,
  val min: Int,
) {
  // What one call holds beside the registry; see callConfig.
  private[utility] var links: Links = Clean.NoLinks

  // The options map this sits in can itself be printed; the registry never is.
  override def toString: String = "CleanConfig(active=" + active + ")"
}

// Everything that leaves the pipeline passes through clean; inside it data
// stays raw, so a hook can still read the header it must add to. See
// docs/explanation/secret-redaction.md.
object Clean {
  private val MAXDEPTH = 32

  // How deep JSON inside JSON strings is read: each level that is written back
  // doubles the backslashes inside it.
  private val MAXNEST = 8

  private val CIRCULAR = "[circular]"
  private val DROP = new Object()

  // The key of what stands in for a body of bytes; its value is the kind.
  private val BINARY = "binary$"

  // An escape that can hide what a JSON string says from a search of the text.
  private val ESCAPED = Pattern.compile("""\\["/u\\]""")

  // An escape that the end of a text cuts short.
  private val CUT = Pattern.compile("""\\(u[0-9a-f]{0,3})?\z""", Pattern.CASE_INSENSITIVE)

  // Where a URL begins in a text, its scheme in any case: as it stands,
  // percent-encoded or in base64.
  private val URL_START = Pattern.compile(
    "https?(?:://|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl)", Pattern.CASE_INSENSITIVE)

  // The search of a text for held links stays linear while no link holds more
  // URLs than this.
  private val MOST_URLS = 8

  // The letters that escape a character in a JSON string, and what each says.
  private val ESCAPES = "\"\\/bfnrt"
  private val CONTROLS = "\"\\/\b\f\n\r\t"

  private[utility] val NoLinks = new Links(Array[String](), Array[Int](), JSet.of())

  // What stands in a text from one place to another, and what to write there.
  private final class Span(val from: Int, val to: Int, val clear: String)

  // A live body of this call that is bytes, and its type. A response read as
  // text does not say how many bytes it was, so it is not sized.
  private final class BinaryBody(val live: List[Object], val media: String, val sized: Boolean) {
    // The same object, or for a string an equal one.
    def holds(v: Object): Boolean =
      live.exists(b => (b eq v) || (v.isInstanceOf[String] && v == b))
  }

  private def normkey(key: Object): String =
    String.valueOf(key).toLowerCase(java.util.Locale.ROOT).replace("-", "").replace("_", "")

  // The names a list of keys gives, each as a key is compared.
  private def cleanKeys(keys: Object): List[String] =
    cleanValues(keys).map(k => normkey(k)).filter(k => "" != k)

  def cleanValues(values: Object): List[String] = values match {
    case l: JList[_] => l.asInstanceOf[JList[Object]].toArray.toList.collect { case s: String => s }
    case _ => Nil
  }

  private def count(v: Object, dflt: Int): Int = v match {
    case n: java.lang.Number =>
      val d = n.doubleValue()
      if (d == Math.floor(d) && 0 <= d && d <= Int.MaxValue) d.toInt else dflt
    case _ => dflt
  }

  // Each clean setting's default: the table's where the spec holds a type, else the spec's.
  def cleanDefaults(): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    for (key <- List("active", "keys", "values", "mask", "hint", "min")) {
      val entry = OptionUtility.OPTION.get("clean." + key)
      out.put(key, if (entry != null && entry.default != null) entry.default
        else OptionUtility.walk(Schema.optspec, if (entry == null) "clean." + key else entry.path))
    }
    out
  }

  def makeCleanConfig(cleanopts: Object): CleanConfig = {
    val opts = Helpers.toMapAny(cleanopts)
    def get(k: String): Object = if (opts == null) null else opts.get(k)
    new CleanConfig(
      java.lang.Boolean.FALSE != get("active"),
      cleanKeys(get("keys")),
      Nil,
      get("mask") match { case s: String => s; case _ => "[redacted]" },
      count(get("hint"), 0),
      Math.max(1, count(get("min"), 4)),
    )
  }

  // A context without a registry (makeError accepts a bare one) still masks
  // by the defaults.
  private def cleanConfig(ctx: Context): CleanConfig = {
    if (ctx != null) ctx.cleancfg match {
      case c: CleanConfig => return c
      case _ =>
    }
    makeCleanConfig(cleanDefaults())
  }

  // The client's registry, and what this call alone masks beside it.
  private def callConfig(ctx: Context): CleanConfig = {
    val cfg = cleanConfig(ctx)
    val held = own(ctx)
    val links = callLinks(ctx, cfg.min)
    if (held.isEmpty && (links eq NoLinks)) return cfg
    val call = new CleanConfig(cfg.active, cfg.keys, longestFirst(cfg.values ++ held), cfg.mask, cfg.hint, cfg.min)
    call.links = links
    call
  }

  private def own(ctx: Context): List[String] =
    (if (ctx == null || ctx.out == null) null else ctx.out.get("clean")) match {
      case held: List[_] => held.asInstanceOf[List[String]]
      case _ => Nil
    }

  // The links a call holds, for a copy of it: work that goes on past its limit
  // must not walk records its caller may change.
  def callLinks(ctx: Context): Links = callLinks(ctx, cleanConfig(ctx).min)

  // The model says where a link may stand: its name need not tell a capability.
  // None is registered, for a list holds many, and an entity keeps its own.
  private def callLinks(ctx: Context, min: Int): Links = {
    if (ctx == null) return NoLinks
    if (ctx.links != null) return ctx.links
    if (ctx.entity == null) return NoLinks
    val paths = Struct.getpath(ctx.config, JList.of("entity", ctx.entity.getName(), "links")) match {
      case l: JList[_] => l
      case _ => return NoLinks
    }

    val met = new HashSet[String]()
    val held = new HashSet[String]()
    val alone = new HashSet[String]()
    def add(v: Object): Unit = v match {
      case link: String if min <= link.length && (0 <= link.indexOf('/') || 0 <= link.indexOf('?')) && met.add(link) =>
        for (form <- forms(link)) {
          val starts = urlStarts(form)
          (if (starts.headOption.contains(0) && starts.size <= MOST_URLS) held else alone).add(form)
        }
      case _ =>
    }

    val fields = new ArrayList[Array[String]]()
    paths.forEach { p =>
      val path = String.valueOf(p)
      if (path.startsWith("header:")) {
        add(Response.headerValue(if (ctx.response == null) null else ctx.response.headers, path.substring(7)))
      }
      else fields.add(path.split("\\.", -1))
    }

    // The list grows as it is walked, and takes each map and list once.
    val nodes = new ArrayList[Object]()
    val walked = Collections.newSetFromMap(new IdentityHashMap[Object, java.lang.Boolean]())
    def walk(v: Object): Unit = v match {
      case _: JMap[_, _] | _: JList[_] => if (walked.add(v)) nodes.add(v)
      case _ =>
    }
    def walkRecord(v: Object): Unit = v match {
      case e: Entity => walk(e.heldData())
      case _ => walk(v)
    }
    walk(ctx.entity.heldData())
    walk(ctx.reqdata)
    val result = ctx.result
    if (result != null) {
      walk(result.body)
      result.resdata match {
        case l: JList[_] => l.asInstanceOf[JList[Object]].forEach(walkRecord(_))
        case one => walkRecord(one)
      }
    }
    var i = 0
    while (i < nodes.size) {
      val node = nodes.get(i)
      i += 1
      node match {
        case m: JMap[_, _] =>
          fields.forEach { path =>
            var at: Object = m
            for (name <- path) at = Struct.getprop(at, name, null)
            add(at)
          }
          m.asInstanceOf[JMap[Object, Object]].values().forEach(walk(_))
        case l: JList[_] => l.asInstanceOf[JList[Object]].forEach(walk(_))
        case _ =>
      }
    }

    // An answer already read has its text on the response before a result is made.
    val response = ctx.response
    val ctype = Response.headerValue(if (response == null) null else response.headers, "content-type")
    val read = if (response == null || Response.isBinaryResponse(ctx.point, ctype)) null else response.body
    val body = if (result == null) null else result.body
    // An event stream, or an answer that did not parse, has its fields there alone.
    (if (result == null || result.text == null) read else result.text) match {
      case text: String if body == null || Struct.getprop(body, Media.RawBody, null) != null =>
        val names = new HashSet[String]()
        fields.forEach(path => names.add(path.last))
        fieldTexts(text, names).foreach(add)
      case _ =>
    }

    if (held.isEmpty && alone.isEmpty) NoLinks else sortLinks(held, alone)
  }

  private def sortLinks(held: JSet[String], alone: JSet[String]): Links = {
    val urls = held.toArray(new Array[String](0)).sorted
    val inner = new Array[Int](urls.length)
    for (i <- urls.indices) {
      var at = i - 1
      while (-1 < at && !urls(i).startsWith(urls(at))) at = inner(at)
      inner(i) = at
    }
    new Links(urls, inner, alone)
  }

  // The longest URL held that a text goes on with from a place, or null. Each
  // one that it does begins the last of them sorted before the text as well.
  private def linkAt(links: Links, text: String, from: Int): String = {
    var at = -1
    var end = links.urls.length
    while (at + 1 < end) {
      val mid = (at + 1 + end) >>> 1
      val url = links.urls(mid)
      val met = same(url, text, from)
      if (met == url.length || (from + met < text.length && url.charAt(met) < text.charAt(from + met))) at = mid
      else end = mid
    }
    val met = if (at < 0) 0 else same(links.urls(at), text, from)
    while (-1 < at && met < links.urls(at).length) at = links.inner(at)
    if (at < 0) null else links.urls(at)
  }

  // How much of a URL a text goes on with, compared where it stands: the rest
  // of the text would be a copy.
  private def same(url: String, text: String, from: Int): Int = {
    val end = Math.min(url.length, text.length - from)
    var at = 0
    while (at < end && url.charAt(at) == text.charAt(from + at)) at += 1
    at
  }

  // encodeURIComponent, byte for byte: URLEncoder differs on space and `~!'()*`.
  private def percentEncode(value: String): String = {
    val out = new StringBuilder()
    for (b <- value.getBytes(StandardCharsets.UTF_8)) {
      val c = b & 0xff
      val ch = c.toChar
      if ((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') ||
          "-_.!~*'()".indexOf(ch) >= 0) out.append(ch)
      else out.append('%').append(String.format("%02X", java.lang.Integer.valueOf(c)))
    }
    out.toString
  }

  // The encoded forms a value travels in.
  private def forms(value: String): List[String] = {
    val out = new ArrayList[String]()
    out.add(value)
    def add(s: String): Unit = if ("" != s && !out.contains(s)) out.add(s)
    try add(Base64.getEncoder.encodeToString(value.getBytes(StandardCharsets.UTF_8)))
    catch { case _: RuntimeException => }
    try add(percentEncode(value))
    catch { case _: RuntimeException => }
    add(between(quote(value)))
    out.toArray(new Array[String](0)).toList
  }

  // Longest first, so a prefix of one value cannot break another.
  private def longestFirst(values: List[String]): List[String] = values.sortBy(-_.length)

  private def register(held: List[String], min: Int, value: Object): List[String] = value match {
    case s: String if min <= s.length =>
      val met = forms(s).filter(form => min <= form.length && !held.contains(form))
      if (met.isEmpty) held else longestFirst(held ++ met)
    case _ => held
  }

  private[utility] def registerValue(cfg: CleanConfig, value: Object): Unit =
    cfg.synchronized { cfg.values = register(cfg.values, cfg.min, value) }

  def cleanAdd(ctx: Context, value: Object): Unit = registerValue(cleanConfig(ctx), value)

  // For a value that is a secret of this call alone, which ends with it: a
  // client that kept each would hold and search more with every download. The
  // list is made anew, since work that may outlive the call has a copy of `out`.
  def cleanAddCall(ctx: Context, value: Object): Unit =
    if (ctx == null || ctx.out == null) cleanAdd(ctx, value)
    else ctx.out.put("clean", register(own(ctx), cleanConfig(ctx).min, value))

  private def maskValue(cfg: CleanConfig, value: String): String =
    if (0 < cfg.hint && value.length > 2 * cfg.hint) cfg.mask + value.substring(value.length - cfg.hint)
    else cfg.mask

  private def cleanString(cfg: CleanConfig, text: String, nest: Int = 0): String = {
    if (cfg.links.alone.contains(text)) return maskValue(cfg, text)
    val spans = fieldSpans(cfg, text, nest)
    if (0 < cfg.links.urls.length) linkSpans(cfg, text, spans)
    var out = maskSpans(cfg, text, spans)
    for (value <- cfg.values) if (out.contains(value)) out = out.replace(value, maskValue(cfg, value))
    out
  }

  // The secrets of a text are masked at once: a mask could hide a name or a
  // link from the next search. A registered value that holds a field, as a key
  // file does, is masked whole.
  private def maskSpans(cfg: CleanConfig, text: String, spans: ArrayList[Span]): String = {
    if (spans.isEmpty) return text

    for (value <- cfg.values) {
      var from = text.indexOf(value)
      while (-1 < from) {
        spans.add(new Span(from, from + value.length, maskValue(cfg, value)))
        from = text.indexOf(value, from + value.length)
      }
    }
    spans.sort((a, b) => if (a.from == b.from) Integer.compare(b.to, a.to) else Integer.compare(a.from, b.from))

    val out = new java.lang.StringBuilder()
    var last = new Span(0, 0, "")
    val it = spans.iterator()
    while (it.hasNext) {
      val span = it.next()
      if (last.to <= span.from) {
        out.append(last.clear).append(text, last.to, span.from)
        last = span
      }
      else if (last.to < span.to) last = new Span(last.from, span.to, cfg.mask)
    }
    out.append(last.clear).append(text, last.to, text.length).toString
  }

  private def urlStarts(text: String): Vector[Int] = {
    val starts = Vector.newBuilder[Int]
    val start = URL_START.matcher(text)
    var at = 0
    while (at < text.length) {
      if (mayStart(text, at) && start.region(at, text.length).lookingAt()) {
        starts += at
        at = start.end
      }
      else at += 1
    }
    starts.result()
  }

  private def linkSpans(cfg: CleanConfig, text: String, spans: ArrayList[Span]): Unit =
    for (at <- urlStarts(text)) {
      val link = linkAt(cfg.links, text, at)
      if (link != null) spans.add(new Span(at, at + link.length, maskValue(cfg, link)))
    }

  // Whether the letters at a place can begin a URL: to try the pattern at every
  // place would take half the time of a clean.
  private def mayStart(text: String, at: Int): Boolean = {
    val next = if (at + 1 < text.length) text.charAt(at + 1) else ' '
    text.charAt(at) match {
      case 'h' | 'H' => 't' == next || 'T' == next
      case 'a' | 'A' | 's' | 'S' => 'h' == next || 'H' == next || 'f' == next || 'F' == next
      case _ => false
    }
  }

  // JSON inside a text: what stands under a sensitive name, and each string
  // that holds JSON or a link in turn. A text need not begin where a string
  // does, so each quote may open one: every second quote belongs to the same
  // reading, which masks a value within another once.
  private def fieldSpans(cfg: CleanConfig, text: String, nest: Int): ArrayList[Span] = {
    val spans = new ArrayList[Span]()
    val named = new HashMap[String, java.lang.Boolean]()
    val alone = cfg.links.alone
    val masked = Array(0, 0)
    var reading = 0
    var at = text.indexOf('"')
    while (-1 < at) {
      val next = stringEnd(text, at)
      val token = text.substring(at, next)
      val from = fieldValue(text, next)
      if (masked(reading) <= from && named.computeIfAbsent(token, t => sensitiveKey(cfg, unquote(t)))) {
        val to = valueEnd(text, from)
        masked(reading) = to
        val value = text.substring(from, to)
        if ("" != value && "null" != value) {
          val held = unquote(value)
          spans.add(new Span(from, to, quote(if (held == null) cfg.mask else maskValue(cfg, held))))
        }
      }
      val held = if (ESCAPED.matcher(token).find()) unquoteCut(token) else null
      if (held != null) {
        val clear = if (nest < MAXNEST) cleanString(cfg, held, nest + 1) else cfg.mask
        if (held != clear) spans.add(new Span(at, next, quote(clear)))
      }
      if (!alone.isEmpty) {
        val link = between(token)
        if (alone.contains(link)) spans.add(new Span(at + 1, at + 1 + link.length, maskValue(cfg, link)))
      }
      reading = 1 - reading
      at = text.indexOf('"', Math.max(at + 1, next - 1))
    }
    spans
  }

  // Where the value of a JSON field begins, for a name that ends at `end`; -1
  // where no value follows it.
  private def fieldValue(text: String, end: Int): Int = {
    val colon = pastSpace(text, end)
    if (colon < text.length && ':' == text.charAt(colon)) pastSpace(text, colon + 1) else -1
  }

  // What a text states, as JSON does, for each field of these names, however it
  // spells them.
  private def fieldTexts(text: String, names: HashSet[String]): List[String] = {
    var out = List[String]()
    var at = text.indexOf('"')
    while (-1 < at) {
      val next = stringEnd(text, at)
      val from = fieldValue(text, next)
      if (-1 < from && from < text.length && '"' == text.charAt(from) &&
          names.contains(unquote(text.substring(at, next)))) {
        out = unquoteCut(text.substring(from, stringEnd(text, from))) :: out
      }
      at = text.indexOf('"', Math.max(at + 1, next - 1))
    }
    out
  }

  private def pastSpace(text: String, at: Int): Int = {
    var past = at
    while (past < text.length && text.charAt(past) <= ' ') past += 1
    past
  }

  // Past the JSON string that begins at `at`.
  private def stringEnd(text: String, at: Int): Int = {
    var i = at + 1
    while (i < text.length) {
      val c = text.charAt(i)
      i += 1
      if ('"' == c) return i
      if ('\\' == c) i += 1
    }
    text.length
  }

  // Past the JSON value that begins at `at`, a list or a map whole.
  private def valueEnd(text: String, at: Int): Int = {
    var depth = 0
    var i = at
    while (i < text.length) {
      val c = text.charAt(i)
      if ('"' == c) {
        i = stringEnd(text, i)
        if (0 == depth) return i
      }
      else {
        if ('{' == c || '[' == c) depth += 1
        else if ('}' == c || ']' == c) {
          if (0 == depth) return i
          depth -= 1
          if (0 == depth) return i + 1
        }
        else if (0 == depth && (',' == c || c <= ' ')) return i
        i += 1
      }
    }
    text.length
  }

  // What a JSON string says; null where the text is no whole one. The SDK's
  // own reader takes escapes that JSON has not.
  private def unquote(token: String): String = {
    val end = token.length - 1
    if (end < 1 || '"' != token.charAt(0) || '"' != token.charAt(end)) return null
    if (token.indexOf('\\') < 0) return token.substring(1, end)
    val out = new java.lang.StringBuilder(end)
    var i = 1
    while (i < end) {
      val c = token.charAt(i)
      i += 1
      if (c < ' ' || '"' == c) return null
      if ('\\' != c) out.append(c)
      else {
        if (end <= i) return null
        val escape = token.charAt(i)
        i += 1
        val at = ESCAPES.indexOf(escape)
        if (-1 < at) out.append(CONTROLS.charAt(at))
        else {
          val code = if ('u' == escape) escapedCode(token, i) else -1
          if (code < 0) return null
          out.append(code.toChar)
          i += 4
        }
      }
    }
    out.toString
  }

  // The code that the hex digits at `at` stand for; -1 where the string ends,
  // or another character stands, before the fourth.
  private def escapedCode(token: String, at: Int): Int = {
    var code = 0
    var i = at
    while (0 <= code && i < at + 4) {
      val digit = token.charAt(i)
      code = if (HexFormat.isHexDigit(digit)) 16 * code + HexFormat.fromHexDigit(digit) else -1
      i += 1
    }
    code
  }

  // As JSON.stringify writes a string, which Struct.jsonify does but for half
  // of a surrogate pair.
  private def quote(text: String): String = {
    val out = new java.lang.StringBuilder()
    Struct.jsonify(text).codePoints().forEach { c =>
      if (0xD800 <= c && c <= 0xDFFF) out.append('\\').append('u').append(Integer.toHexString(c))
      else out.appendCodePoint(c)
    }
    out.toString
  }

  // What stands between a string's quotes, the last of which a cut text lacks.
  private def between(token: String): String = token.drop(1).stripSuffix("\"")

  // As unquote, for a string that may run past the end of its text.
  private def unquoteCut(token: String): String = {
    val whole = unquote(token)
    if (whole != null) return whole
    val closed = unquote(token + '"')
    if (closed != null) closed else unquote(CUT.matcher(token).replaceFirst("") + '"')
  }

  private def sensitiveKey(cfg: CleanConfig, key: Object): Boolean = {
    if (key == null || key.isInstanceOf[java.lang.Number]) return false
    val nk = normkey(key)
    cfg.keys.exists(k => nk.contains(k))
  }

  private def isfunc(v: Object): Boolean = {
    val cls = v.getClass
    cls.isSynthetic || cls.getInterfaces.exists { i =>
      i.getName.startsWith("java.util.function.") || i.getName.startsWith("scala.Function")
    }
  }

  private def stackOf(err: Throwable): String = {
    val sw = new StringWriter()
    err.printStackTrace(new PrintWriter(sw))
    sw.toString
  }

  // The UTF-8 length a string is sent with, counted rather than encoded.
  private def utf8Length(text: String): Int = {
    var n = 0
    var i = 0
    while (i < text.length) {
      val c = text.charAt(i)
      if (c < 0x80) {
        n += 1
      } else if (c < 0x800) {
        n += 2
      } else if (!Character.isSurrogate(c)) {
        n += 3
      } else if (Character.isHighSurrogate(c) && i + 1 < text.length &&
          Character.isLowSurrogate(text.charAt(i + 1))) {
        n += 4
        i += 1
      } else {
        // An unpaired half is sent as one replacement byte.
        n += 1
      }
      i += 1
    }
    n
  }

  // The request body of a point the model marks binary, and a response body
  // that is bytes. A string shorter than the registry accepts is not told
  // from ordinary text.
  private def binaryBodies(ctx: Context, cfg: CleanConfig): List[BinaryBody] = {
    if (ctx == null) return Nil
    def isBody(v: Object): Boolean = v match {
      case null => false
      case s: String => cfg.min <= s.length
      case _ => true
    }
    var bodies: List[BinaryBody] = Nil

    val body = Struct.getprop(ctx.point, "body")
    if ("raw" == Struct.getprop(body, "kind") &&
        java.lang.Boolean.TRUE == Struct.getprop(body, "binary")) {
      val lifted = if (ctx.sources == null) null else ctx.sources.get(Media.RawBody)
      val raw = if (lifted != null) lifted else if (ctx.reqdata == null) null else ctx.reqdata.get(Media.RawBody)
      val data = raw match { case s: BinarySource => s.data; case _ => null }
      val media = Struct.getprop(body, "media") match { case s: String => s; case _ => null }
      bodies = bodies :+ new BinaryBody(
        List(if (ctx.spec == null) null else ctx.spec.body, raw, data).filter(isBody), media, true)
    }

    // An encoded multipart body, and a form body that carries a file.
    val kind = Struct.getprop(body, "kind")
    val files = Struct.getprop(body, "fields") match {
      case l: JList[_] => l.toArray.exists(f => java.lang.Boolean.TRUE == Struct.getprop(f, "binary"))
      case _ => false
    }
    if ("multipart" == kind || ("form" == kind && files)) {
      val sent = Response.headerValue(if (ctx.spec == null) null else ctx.spec.headers, "content-type")
      bodies = bodies :+ new BinaryBody(
        List(if (ctx.spec == null) null else ctx.spec.body).filter(isBody), if (sent.isEmpty) null else sent, true)
    }

    val response = ctx.response
    if (response != null) {
      val ctype = Response.headerValue(response.headers, "content-type")
      if (untakenLink(ctx) || Response.isBinaryResponse(ctx.point, ctype)) {
        bodies = bodies :+ new BinaryBody(
          List(response.body, if (ctx.result == null) null else ctx.result.text).filter(isBody),
          if (ctype.isEmpty) null else ctype, false)
      }
    }

    bodies.filter(_.live.nonEmpty)
  }

  // What a link states for itself is secret, so its answer's text is not shown
  // until it is taken.
  private def untakenLink(ctx: Context): Boolean =
    ctx.transfer != null && ctx.transfer.get("answered").isInstanceOf[Function1[_, _]] &&
      (ctx.result == null || ctx.result.body == null)

  // Bytes are described, never copied (ADR-006): the kind, and the size and
  // media type where they are known. A string is bytes only as a live body.
  // Null for a value that is not bytes.
  private def describeBinary(v: Object, bins: List[BinaryBody]): JMap[String, Object] = {
    val bin = bins.find(_.holds(v)).orNull
    val desc = new LinkedHashMap[String, Object]()

    v match {
      case s: String =>
        if (bin == null) return null
        desc.put(BINARY, "bytes")
        if (bin.sized) desc.put("size", java.lang.Integer.valueOf(utf8Length(s)))
      case b: Array[Byte] =>
        desc.put(BINARY, "bytes")
        desc.put("size", java.lang.Integer.valueOf(b.length))
      case b: ByteBuffer =>
        desc.put(BINARY, "bytes")
        desc.put("size", java.lang.Integer.valueOf(b.remaining()))
      case _: InputStream | _: Reader =>
        desc.put(BINARY, "stream")
      case _ => return null
    }

    if (bin != null && bin.media != null) desc.put("type", bin.media)
    desc
  }

  // The SDK's own objects have no serialisation hook, so this is the record
  // each one leaves as. The context stays raw on the error and is not here.
  private def record(v: Object): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    v match {
      case e: Throwable =>
        out.put("message", if (e.getMessage == null) "" else e.getMessage)
        out.put("stack", stackOf(e))
        e match {
          case se: SdkError =>
            out.put("sdk", se.sdk)
            out.put("code", se.code)
            out.put("status", java.lang.Integer.valueOf(se.status))
            out.put("result", se.result)
            out.put("spec", se.spec)
          case _ =>
        }
      case s: Spec =>
        out.put("method", s.method)
        out.put("base", s.base)
        out.put("prefix", s.prefix)
        out.put("suffix", s.suffix)
        out.put("path", s.path)
        out.put("url", s.url)
        out.put("params", s.params)
        out.put("query", s.query)
        out.put("headers", s.headers)
        out.put("body", s.body)
        out.put("step", s.step)
      case r: Result =>
        out.put("ok", java.lang.Boolean.valueOf(r.ok))
        out.put("status", java.lang.Integer.valueOf(r.status))
        out.put("statusText", r.statusText)
        out.put("headers", r.headers)
        out.put("body", r.body)
        out.put("text", r.text)
        out.put("resdata", r.resdata)
        out.put("resmatch", r.resmatch)
        out.put("err", r.err)
        out.put("paging", r.paging)
      case r: Response =>
        out.put("status", java.lang.Integer.valueOf(r.status))
        out.put("statusText", r.statusText)
        out.put("headers", r.headers)
        out.put("body", r.body)
        out.put("err", r.err)
      case o: Operation =>
        out.put("entity", o.entity)
        out.put("name", o.name)
        out.put("input", o.input)
      case c: Context =>
        out.put("id", c.id)
        out.put("op", c.op)
        out.put("spec", c.spec)
        out.put("entity", c.entity)
        out.put("result", c.result)
        out.put("response", c.response)
        out.put("meta", c.meta)
      case e: Entity =>
        out.put("name", e.getName())
        out.put("data", try e.data() catch { case _: RuntimeException => null })
      case _ =>
    }
    out
  }

  // A masked plain-data copy: functions dropped, cycles cut, and nothing
  // shared with the live value, whose spec must stay raw.
  private def snapshot(cfg: CleanConfig, bin: List[BinaryBody], v: Object, key: Object, depth: Int,
      seen: IdentityHashMap[Object, Object]): Object = {
    if (v == null || (v eq Struct.UNDEF)) return v

    v match {
      case s: String =>
        if (sensitiveKey(cfg, key)) return maskValue(cfg, s)
        val described = describeBinary(s, bin)
        return if (described != null) described else cleanString(cfg, s)
      case _ =>
    }

    if (isfunc(v)) return DROP

    v match {
      case _: java.lang.Number | _: java.lang.Boolean | _: java.lang.Character =>
        return if (sensitiveKey(cfg, key)) cfg.mask else v
      case _ =>
    }

    if (MAXDEPTH <= depth || seen.containsKey(v)) return CIRCULAR

    if (sensitiveKey(cfg, key)) return cfg.mask

    v match {
      case source: BinarySourceBase => return source.describe()
      case plan: BodyPlan => return plan.describe()
      case _ =>
    }

    val desc = describeBinary(v, bin)
    if (desc != null) return desc

    seen.put(v, v)
    try {
      v match {
        case l: JList[_] =>
          val out = new ArrayList[Object]()
          var i = 0
          val it = l.asInstanceOf[JList[Object]].iterator()
          while (it.hasNext) {
            val s = snapshot(cfg, bin, it.next(), java.lang.Integer.valueOf(i), depth + 1, seen)
            if (s ne DROP) out.add(s)
            i += 1
          }
          out
        case m: JMap[_, _] => plain(cfg, bin, m, depth, seen)
        case _: Throwable | _: Spec | _: Result | _: Response | _: Operation | _: Context | _: Entity =>
          plain(cfg, bin, record(v), depth, seen)
        case _ => cleanString(cfg, v.toString)
      }
    }
    finally seen.remove(v)
  }

  private def plain(cfg: CleanConfig, bin: List[BinaryBody], m: JMap[_, _], depth: Int,
      seen: IdentityHashMap[Object, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    val it = m.asInstanceOf[JMap[Object, Object]].entrySet().iterator()
    while (it.hasNext) {
      val e = it.next()
      val s = snapshot(cfg, bin, e.getValue, e.getKey, depth + 1, seen)
      if (s ne DROP) out.put(cleanName(cfg, out, String.valueOf(e.getKey)), s)
    }
    out
  }

  // A registered value used as a map key is masked like any other string;
  // keys that mask alike take a counter, so none is lost.
  private def cleanName(cfg: CleanConfig, out: JMap[String, Object], key: String): String = {
    val name = cleanString(cfg, key)
    if (name == key || !out.containsKey(name)) return name
    var i = 1
    while (out.containsKey(name + "#" + i)) i += 1
    name + "#" + i
  }

  // With no context there is no operation's body to name: bytes go by type alone.
  private[utility] def cleanWith(cfg: CleanConfig, value: Object, ctx: Context = null): Object = {
    if (!cfg.active) return value

    value match {
      case s: String => return cleanString(cfg, s)
      case err: SdkError =>
        // Cleaned in place, since it is about to be thrown.
        val bin = binaryBodies(ctx, cfg)
        err.msg = cleanString(cfg, err.msg)
        err.code = cleanString(cfg, err.code)
        err.result = snapshot(cfg, bin, err.result, "result", 1, new IdentityHashMap[Object, Object]())
        err.spec = snapshot(cfg, bin, err.spec, "spec", 1, new IdentityHashMap[Object, Object]())
        return err
      // A throwable's message is fixed, so a foreign one leaves as a cleaned
      // copy of the SDK's own error, without the raw one as its cause.
      case t: Throwable =>
        return new SdkError("", cleanString(cfg, if (t.getMessage == null) String.valueOf(t) else t.getMessage), null)
      case _ =>
    }

    val out = snapshot(cfg, binaryBodies(ctx, cfg), value, null, 0, new IdentityHashMap[Object, Object]())
    if (out eq DROP) null else out
  }

  def clean(ctx: Context, v: Object): Object =
    if (cleanConfig(ctx).active) cleanWith(callConfig(ctx), v, ctx) else v

  def cleanKey(ctx: Context, key: Object): Boolean = sensitiveKey(cleanConfig(ctx), key)

  // Every scalar under a sensitive name, at any depth and of any shape: a
  // credential mistyped as a map or a number is still a credential, and a
  // message about it can quote it.
  private[utility] def addSensitiveWith(cfg: CleanConfig, v: Object): Unit =
    addSensitive(cfg, v, false, 0, new IdentityHashMap[Object, Object]())

  private[utility] def cleanAddSensitive(ctx: Context, v: Object): Unit =
    addSensitiveWith(cleanConfig(ctx), v)

  // A credential by its record: every scalar it holds, whatever its key.
  private[utility] def addSecret(cfg: CleanConfig, v: Object): Unit =
    addSensitive(cfg, v, true, 0, new IdentityHashMap[Object, Object]())

  private def addSensitive(cfg: CleanConfig, v: Object, under: Boolean, depth: Int,
      seen: IdentityHashMap[Object, Object]): Unit = {
    if (v == null || MAXDEPTH <= depth) return
    v match {
      case s: String => if (under) registerValue(cfg, s)
      case n: java.lang.Number =>
        if (under) for (text <- Seq(n.toString, Struct.stringify(n), Plain.wireText(n))) registerValue(cfg, text)
      case _ if seen.containsKey(v) =>
      case m: JMap[_, _] =>
        seen.put(v, v)
        val it = m.asInstanceOf[JMap[Object, Object]].entrySet().iterator()
        while (it.hasNext) {
          val e = it.next()
          addSensitive(cfg, e.getValue, under || sensitiveKey(cfg, e.getKey), depth + 1, seen)
        }
      case l: JList[_] =>
        seen.put(v, v)
        val it = l.asInstanceOf[JList[Object]].iterator()
        while (it.hasNext) addSensitive(cfg, it.next(), under, depth + 1, seen)
      case _ =>
    }
  }

  // The caller holds the explain map, so the cleaned copy is written back
  // into it rather than swapped for it.
  private[utility] def cleanExplain(ctx: Context): Unit = {
    val explain = ctx.ctrl.explain
    if (explain == null) return
    val cleaned = Helpers.toMapAny(clean(ctx, explain))
    if (cleaned != null && (cleaned ne explain)) {
      val live = Helpers.toMapAny(explain.get("fetchdef"))
      val copied = Helpers.toMapAny(cleaned.get("fetchdef"))
      if (live != null && copied != null) cleaned.put("fetchdef", sentFetchdef(copied, live))
      explain.clear()
      explain.putAll(cleaned)
    }
    // With clean off it is the live result, whose data the entity holds.
    explain.get("result") match {
      case live: Result => explain.put("result", live.detached())
      case _ =>
    }
  }

  // The body is serialised here, where clean cannot mask a field by its name,
  // so only its size is kept; explain.spec.body holds the payload. A record
  // cleaned before has no body left, and keeps the size it was given.
  private def sentFetchdef(cleaned: JMap[String, Object], live: JMap[String, Object]): JMap[String, Object] = {
    val fetchdef = new LinkedHashMap[String, Object]()
    for (key <- Seq("url", "method", "headers")) {
      if (cleaned.containsKey(key)) fetchdef.put(key, cleaned.get(key))
    }
    val size: Object = live.get("body") match {
      case s: String => java.lang.Integer.valueOf(s.length)
      case b: Array[Byte] => java.lang.Integer.valueOf(b.length)
      case _ => live.get("bodySize")
    }
    if (size != null) fetchdef.put("bodySize", size)
    fetchdef
  }

  // Whether a named value is a secret: by its name, or by one that clean finds
  // in it. Answered with clean off too: a redirect asks, not a diagnostic.
  def cleanSecret(ctx: Context, key: Object, value: Object): Boolean = {
    val cfg = callConfig(ctx)
    sensitiveKey(cfg, key) || (value match {
      case text: String => text != cleanString(cfg, text)
      case _ => false
    })
  }
}

object Done {
  def done(ctx: Context): Object = {
    if (ctx.ctrl.explain != null) {
      Clean.cleanExplain(ctx)
      val rm = Helpers.toMapAny(ctx.ctrl.explain.get("result"))
      if (rm != null) rm.remove("err")
    }

    if (ctx.result != null && ctx.result.ok) return ctx.result.resdata

    MakeError.makeError(ctx, null)
  }
}

object Param {
  def param(ctx: Context, paramdef: ParamDef): Object = {
    val key = if (paramdef.name == null) "" else paramdef.name

    val akey = alias(ctx.point, key)
    if (ctx.spec != null && "" != akey &&
      Struct.getprop(ctx.reqmatch, key, null) == null && Struct.getprop(ctx.matchData, key, null) == null) {
      ctx.spec.alias.put(akey, key)
    }

    paramValue(ctx, ctx.point, key)
  }

  // The name a point gives a parameter in the call, if it renames it.
  def alias(point: Object, key: String): String = {
    if (point == null) return ""
    val aliasMap = Helpers.toMapAny(Struct.getprop(point, "alias"))
    if (aliasMap == null) return ""
    Struct.getprop(aliasMap, key) match { case ak: String => ak; case _ => "" }
  }

  // The value the call or its entity gives a point's parameter, under its
  // name or the point's alias for it, else the client's default for a
  // declared one.
  def paramValue(ctx: Context, point: Object, key: String): Object = {
    val akey = alias(point, key)

    var v = Struct.getprop(ctx.reqmatch, key, null)
    if (v == null) v = Plain.plain(Struct.getprop(ctx.matchData, key, null))
    if (v == null && "" != akey) v = Struct.getprop(ctx.reqmatch, akey, null)
    if (v == null) v = Struct.getprop(ctx.reqdata, key, null)
    if (v == null) v = Plain.plain(Struct.getprop(ctx.data, key, null))
    if (v == null && "" != akey) {
      v = Struct.getprop(ctx.reqdata, akey, null)
      if (v == null) v = Plain.plain(Struct.getprop(ctx.data, akey, null))
    }
    if (v == null) {
      ParamDef.list(point).find(pd => key == pd.name).foreach { pd =>
        v = paramDefault(ctx, key, pd.orig)
      }
    }
    v
  }

  // The name a call gives an argument: the model's, unless only the other is given.
  def givenName(ctx: Context, name: String, other: String): String = {
    def gives(key: String): Boolean = Seq[Object](ctx.reqmatch, ctx.reqdata, ctx.matchData, ctx.data)
      .exists(held => Struct.getprop(held, key, null) != null)
    if ("" != other && !gives(name) && gives(other)) other else name
  }

  // The client's params option for a parameter, under the model's name for
  // it, else the API's.
  def paramDefault(ctx: Context, name: String, orig: String = null): Object = {
    val params = OptionUtility.option(ctx, OptionUtility.OPTION.get("params"))

    var v = Struct.getprop(params, name, null)
    if (v == null && orig != null && orig.nonEmpty) v = Struct.getprop(params, orig, null)
    v
  }

  // A model-names table beside the config it came from.
  private final class ModelNames(val config: JMap[String, Object], val names: Map[String, List[String]])

  @volatile private var modelNamesLast: ModelNames = null

  private def values(v: Object): Seq[AnyRef] = v match {
    case m: JMap[_, _] => m.values.toArray.toSeq
    case _ => Seq.empty
  }

  private def items(v: Object): Seq[AnyRef] = v match {
    case l: JList[_] => l.toArray.toSeq
    case _ => Seq.empty
  }

  // The model's names for each name the API gives a path parameter, sorted,
  // from every point the config declares. Derived once per config.
  private def modelNames(config: JMap[String, Object]): Map[String, List[String]] = {
    val last = modelNamesLast
    if (config != null && last != null && (last.config eq config)) return last.names

    val found = scala.collection.mutable.Map[String, scala.collection.mutable.TreeSet[String]]()
    for {
      entity <- values(Struct.getprop(config, "entity", null))
      op <- values(Struct.getprop(entity, "op", null))
      point <- items(Struct.getprop(op, "points", null))
      pd <- ParamDef.list(point)
    } {
      (pd.name, pd.orig) match {
        case (name: String, orig: String) if name.nonEmpty && orig.nonEmpty =>
          found.getOrElseUpdate(orig, scala.collection.mutable.TreeSet[String]()) += name
        case _ =>
      }
    }

    val names = found.map { case (orig, named) => orig -> named.toList }.toMap
    if (config != null) modelNamesLast = new ModelNames(config, names)
    names
  }

  // The client's params option for a placeholder of a direct call's path,
  // which has no point to name its parameter: under the first model name the
  // API's name stands for, in sorted order, that the option holds, else the
  // API's.
  private def directDefault(ctx: Context, name: String): Object =
    modelNames(ctx.config).getOrElse(name, Nil).iterator
      .map(model => paramDefault(ctx, model))
      .find(_ != null)
      .getOrElse(paramDefault(ctx, name))

  private val Placeholder = "\\{([^{}/]+)\\}".r

  // A direct call's path parameters: the call's own, and the client's params
  // option for each other placeholder its path names.
  def directParams(ctx: Context, path: String, params: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    if (params != null) out.putAll(params)

    for (found <- Placeholder.findAllMatchIn(if (path == null) "" else path)) {
      val name = found.group(1)
      if (out.get(name) == null) {
        val v = directDefault(ctx, name)
        if (v != null) out.put(name, v)
      }
    }
    out
  }

  // The arguments a point declares in one location, query or header, each as
  // (name, wire, value, held): the name it travels under, the value this call
  // passes in its match or else its data, and whether the entity's match holds
  // that. It gives one only to a call through a binary handle, which takes
  // none of its own; no stored data gives one.
  def callArgs(ctx: Context, kind: String): Seq[(String, String, Object, Boolean)] =
    declaredArgs(ctx.point, kind).filter(ad => argText(ad, "name") != null).map { ad =>
      val name = argText(ad, "name")
      val orig = argText(ad, "orig")
      var own = Struct.getprop(ctx.reqmatch, name, null)
      if (own == null) own = Struct.getprop(ctx.reqdata, name, null)
      val v = Plain.plain(if (own == null) heldArg(ctx, ctx.point, ad) else own)
      (name, if (orig == null) name else orig, v, own == null && v != null)
    }

  def declaredArgs(point: Object, kind: String): Seq[Object] =
    if (point == null) Seq.empty else items(Struct.getpath(point, java.util.List.of("args", kind)))

  // The query parameter of a name: the one sent under it, else the one the model calls so.
  def queryArg(point: Object, name: String): Object = {
    val args = declaredArgs(point, "query")
    args.find(arg => name == argText(arg, "orig")).orElse(args.find(arg => name == argText(arg, "name"))).orNull
  }

  private def argText(arg: Object, key: String): String = Struct.getprop(arg, key, null) match {
    case text: String if text.nonEmpty => text
    case _ => null
  }

  // Whether a binary handle, or an upload session, makes the call.
  def throughHandle(ctx: Context): Boolean = ctx.ctrl != null && ctx.ctrl.transfer != null

  // What the entity's match holds for an argument of a call through a handle,
  // by its name or the name it is sent by, unless that is another argument's
  // name.
  private def heldArg(ctx: Context, point: Object, arg: Object): Object = {
    if (!throughHandle(ctx)) return null
    val orig = argText(arg, "orig")
    val v = Plain.plain(Struct.getprop(ctx.matchData, argText(arg, "name"), null))
    if (v != null || orig == null || Seq("params", "query", "header", "cookie").exists(kind =>
      declaredArgs(point, kind).exists(one => orig == argText(one, "name")))) v
    else Plain.plain(Struct.getprop(ctx.matchData, orig, null))
  }

  // That or, for a query argument, what the client's params option gives.
  def handleArg(ctx: Context, point: Object, kind: String, arg: Object): Object = {
    val held = heldArg(ctx, point, arg)
    if (held != null || "query" != kind || !throughHandle(ctx)) held
    else paramDefault(ctx, argText(arg, "name"), argText(arg, "orig"))
  }
}
