package SCALAPACKAGE.utility

import java.io.{InputStream, PrintWriter, Reader, StringWriter}
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, Base64, IdentityHashMap, LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

object MakeContext {
  def makeContext(ctxmap: JMap[String, Object], basectx: Context): Context =
    new Context(ctxmap, basectx)
}

// The derived clean block: built by makeOptions from the raw input, grown by
// cleanAdd for as long as the client lives (features register later).
final class CleanConfig(
  val active: Boolean,
  @volatile var keys: List[String],
  val values: ArrayList[String],
  val mask: String,
  val hint: Int,
  val min: Int,
) {
  // The options map this sits in can itself be printed; the registry never is.
  override def toString: String = "CleanConfig(active=" + active + ")"
}

// Everything that leaves the pipeline passes through clean; inside it data
// stays raw, so a hook can still read the header it must add to. See
// docs/explanation/secret-redaction.md.
object Clean {
  private val MAXDEPTH = 32
  private val CIRCULAR = "[circular]"
  private val DROP = new Object()

  // The key of what stands in for a body of bytes; its value is the kind.
  private val BINARY = "binary$"

  // What a copy does not enter: the values it is within, and each it cut
  // short, as the ways through many that all hold one another are countless.
  private final class Seen {
    val held = new IdentityHashMap[Object, Object]()
    var cuts = 0
  }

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
      new ArrayList[String](),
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
    try {
      val j = Struct.jsonify(value)
      if (j.length >= 2) add(j.substring(1, j.length - 1))
    }
    catch { case _: RuntimeException => }
    out.toArray(new Array[String](0)).toList
  }

  private[utility] def registerValue(cfg: CleanConfig, value: Object): Unit = value match {
    case s: String if s.length >= cfg.min =>
      cfg.synchronized {
        var changed = false
        for (form <- forms(s)) {
          if (form.length >= cfg.min && !cfg.values.contains(form)) {
            cfg.values.add(form)
            changed = true
          }
        }
        if (changed) cfg.values.sort(new java.util.Comparator[String] {
          def compare(a: String, b: String): Int = Integer.compare(b.length, a.length)
        })
      }
    case _ =>
  }

  def cleanAdd(ctx: Context, value: Object): Unit = registerValue(cleanConfig(ctx), value)

  private def maskValue(cfg: CleanConfig, value: String): String =
    if (0 < cfg.hint && value.length > 2 * cfg.hint) cfg.mask + value.substring(value.length - cfg.hint)
    else cfg.mask

  private def cleanString(cfg: CleanConfig, text: String): String = {
    val values = cfg.synchronized { new ArrayList[String](cfg.values) }
    var out = text
    val it = values.iterator()
    while (it.hasNext) {
      val v = it.next()
      if (out.contains(v)) out = out.replace(v, maskValue(cfg, v))
    }
    out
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
      if (Response.isBinaryResponse(ctx.point, ctype)) {
        bodies = bodies :+ new BinaryBody(
          List(response.body, if (ctx.result == null) null else ctx.result.text).filter(isBody),
          if (ctype.isEmpty) null else ctype, false)
      }
    }

    bodies.filter(_.live.nonEmpty)
  }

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
      seen: Seen): Object = {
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

    if (MAXDEPTH <= depth || (v eq Plain.Loop)) return CIRCULAR
    if (seen.held.containsKey(v)) {
      seen.cuts += 1
      return CIRCULAR
    }

    if (sensitiveKey(cfg, key)) return cfg.mask

    v match {
      case source: BinarySourceBase => return source.describe()
      case plan: BodyPlan => return plan.describe()
      case _ =>
    }

    val desc = describeBinary(v, bin)
    if (desc != null) return desc

    val cuts = seen.cuts
    seen.held.put(v, v)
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
    finally if (cuts == seen.cuts) seen.held.remove(v)
  }

  private def plain(cfg: CleanConfig, bin: List[BinaryBody], m: JMap[_, _], depth: Int,
      seen: Seen): JMap[String, Object] = {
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
        err.result = snapshot(cfg, bin, err.result, "result", 1, new Seen)
        err.spec = snapshot(cfg, bin, err.spec, "spec", 1, new Seen)
        return err
      // A throwable's message is fixed, so a foreign one leaves as a cleaned
      // copy of the SDK's own error, without the raw one as its cause.
      case t: Throwable =>
        return new SdkError("", cleanString(cfg, if (t.getMessage == null) String.valueOf(t) else t.getMessage), null)
      case _ =>
    }

    val out = snapshot(cfg, binaryBodies(ctx, cfg), value, null, 0, new Seen)
    if (out eq DROP) null else out
  }

  def clean(ctx: Context, v: Object): Object = cleanWith(cleanConfig(ctx), v, ctx)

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

  // Whether a named value is a secret: by its name, or by a registered value
  // it holds. Answered with clean off too: a redirect asks, not a diagnostic.
  def cleanSecret(ctx: Context, key: Object, value: Object): Boolean = {
    val cfg = cleanConfig(ctx)
    if (sensitiveKey(cfg, key)) return true
    value match {
      case text: String =>
        val values = cfg.synchronized { new ArrayList[String](cfg.values) }
        val it = values.iterator()
        while (it.hasNext) if (text.contains(it.next())) return true
        false
      case _ => false
    }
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
