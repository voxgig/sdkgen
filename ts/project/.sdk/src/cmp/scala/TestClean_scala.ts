
import {
  Content,
  File,
  cleanSkips,
  cmp,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


import type { Model } from '@voxgig/apidef'


// The canary sweep (test/clean.test.ts in the ts reference): canaries in
// every credential slot, every diagnostic feature on with a capturing sink,
// a real operation through every outcome, every string that leaves searched
// for the canaries and for a body of bytes, and a negative control for each.
// A scala-cli main of its own, named in the Makefile's test target.
const TestClean = cmp(function TestClean(props: any) {
  const model: Model = props.ctx$.model
  const authFact = fact(model.main[KIT], 'auth')
  const target = props.target
  const scalapackage: string = props.scalapackage

  const SDK = model.const.Name + 'SDK'

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  File({ name: 'SdkCleanTestMain.' + target.ext }, () =>
    Content(render(scalapackage, SDK, auth, cleanSkips(model))))
})


type AuthSpec = { suppressed: boolean, where: string, name: string, basic: boolean }


function render(scalapackage: string, SDK: string, auth: AuthSpec,
  skips: { body: string, raw: string[], answer: string }): string {
  return `// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.
// Run: scala-cli run . --main-class SdkCleanTestMain

import java.io.{ByteArrayInputStream, IOException, InputStream, PrintWriter, StringWriter}
import java.lang.reflect.{InvocationTargetException, Method, Modifier}
import java.net.{Authenticator, CookieHandler, ProxySelector, URI, URLEncoder}
import java.net.http.{HttpClient, HttpHeaders, HttpRequest, HttpResponse}
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.time.Duration
import java.util.{ArrayList, Base64, LinkedHashMap, Optional, TreeMap, List => JList, Map => JMap}
import java.util.concurrent.{CompletableFuture, ConcurrentHashMap, Executor, Flow}
import java.util.function.{Consumer, Supplier}
import javax.net.ssl.{SSLContext, SSLParameters, SSLSession}
import java.util.logging.{Handler, Level, LogRecord, Logger}

import ${scalapackage}.core.{Config, Context, Helpers, OptionEntry, Response, Result, SdkEntity, SdkError, Spec, ${SDK}}
import ${scalapackage}.feature.BaseFeature
import ${scalapackage}.utility.{CleanConfig, Json, OptionUtility}
import ${scalapackage}.utility.struct.Struct

object SdkCleanTestMain {

  // Generated: the credential's wire placement is fixed when the SDK is built.
  private val AUTH_SUPPRESSED = ${auth.suppressed}
  private val AUTH_WHERE = "${scalastr(auth.where)}"
  private val AUTH_NAME = "${scalastr(auth.name)}"

  private val CANARY_CREDENTIAL = "CANARY-APIKEY-k9x2m7q4p1"
  private val CANARY_SECRET = "CANARY-SECRET-w3e8r5t2y6"
  private val CANARY_HEADER = "CANARY-HEADER-z1x4c7v0b3"
  private val CANARY_VALUE = "CANARY-VALUE-n5m8b2v9c4"

  // The options the client's set binds, its credential's first.
  private lazy val KEYS: List[String] = SdkTestSupport.setIds(SdkTestSupport.setOf())

  // The values a sweep's client registers. Where the client takes no
  // credential, nothing else registers the credential canary the scenarios quote.
  private lazy val VALUES: JList[Object] =
    SdkTestSupport.jl((CANARY_VALUE :: (if (KEYS.isEmpty) List(CANARY_CREDENTIAL) else Nil))*)

  private val MASK = "[redacted]"

  private def b64(s: String): String =
    Base64.getEncoder.encodeToString(s.getBytes(StandardCharsets.UTF_8))

  // Every other credential record holds a canary of its own, which the client
  // registers by the record's secret flag, wherever the model moves it.
  private lazy val FILLED: List[String] = OptionUtility.OPTION.keySet.toArray.toList.map(String.valueOf)
    .filter(id => OptionUtility.walk(SdkTestSupport.credential(CANARY_CREDENTIAL, CANARY_SECRET),
      SdkTestSupport.settingPath(id)) != null)

  private lazy val RECORDS: List[(String, String)] = OptionUtility.OPTION.entrySet.toArray.toList
    .map(_.asInstanceOf[java.util.Map.Entry[String, OptionEntry]])
    .filter(e => e.getValue.active && e.getValue.secret && !FILLED.contains(e.getKey))
    .zipWithIndex.map { case (e, i) =>
      (e.getKey, "CANARY-RECORD" + i + "-" + e.getKey.replaceAll("[^A-Za-z0-9]", "") + "-q7w3e1")
    }

  // Every form a canary can travel in.
  private lazy val FORMS: List[String] =
    (List(CANARY_CREDENTIAL, CANARY_SECRET, CANARY_HEADER, CANARY_VALUE) ++ RECORDS.map(_._2))
      .flatMap(v => List(v, b64(v), URLEncoder.encode(v, StandardCharsets.UTF_8))) :+
      b64(CANARY_CREDENTIAL + ":" + CANARY_SECRET)

  // The marker a body of bytes carries.
  private val CONTENT = "CANARY-CONTENT-b7n3v9x1c5"
  private val CONTENT_BYTES: Array[Byte] = CONTENT.getBytes(StandardCharsets.UTF_8)

  // The marker a response of bytes carries, as the default transport hands
  // on a body it read into text.
  private val RESPONSE = "CANARY-RESPONSE-k2m8q4w6z0"

  // A secret that the SDK is never told of, which only its field's name gives away.
  private val FIELD = "CANARY-FIELD-h4g7j2k9l1"

  // Every value this SDK accepts as a raw body.
  private val CARRIERS: List[(String, () => Object)] = List(
    ("Array[Byte]", () => CONTENT_BYTES.clone()),
    ("InputStream", () => new ByteArrayInputStream(CONTENT_BYTES)),
    ("String", () => CONTENT),
  )

  final class Sink(val name: String, val text: String)

  private def om(kv: (String, Object)*): JMap[String, Object] = SdkTestSupport.om(kv*)
  private def I(n: Int): java.lang.Integer = java.lang.Integer.valueOf(n)
  private def B(b: Boolean): java.lang.Boolean = java.lang.Boolean.valueOf(b)

  // Every string a value holds, private fields included, as a debugger shows them.
  private def dump(v: Any, depth: Int = 0): String =
    if (v == null || 12 < depth) ""
    else v match {
      case s: String => s
      case m: JMap[_, _] =>
        val out = new StringBuilder("{")
        val it = m.entrySet().iterator()
        while (it.hasNext) {
          val e = it.next()
          out.append(dump(e.getKey, depth + 1)).append('=').append(dump(e.getValue, depth + 1)).append(' ')
        }
        out.append('}').toString
      case l: java.lang.Iterable[_] =>
        val out = new StringBuilder("[")
        val it = l.iterator()
        while (it.hasNext) out.append(dump(it.next(), depth + 1)).append(' ')
        out.append(']').toString
      case _ if v.getClass.getName.startsWith("java.") || v.getClass.getName.startsWith("scala.") =>
        String.valueOf(v)
      case _ =>
        v.getClass.getDeclaredFields.filter(f => !Modifier.isStatic(f.getModifiers)).map { f =>
          try { f.trySetAccessible(); dump(f.get(v), depth + 1) } catch { case _: Exception => "" }
        }.mkString("{", " ", "}")
    }

  private def hasFeature(name: String): Boolean = {
    val fm = Helpers.toMapAny(Config.sharedConfig().get("feature"))
    fm != null && fm.get(name) != null
  }

  // Header maps keep the caller's spelling; the assertion should not care.
  private def header(map: Object, name: String): Object = {
    val m = Helpers.toMapAny(map)
    if (m == null) return null
    val it = m.entrySet().iterator()
    while (it.hasNext) {
      val e = it.next()
      if (e.getKey.equalsIgnoreCase(name)) return e.getValue
    }
    null
  }

  private def leaks(text: String): List[String] = FORMS.filter(f => text.contains(f))

  // The forms bytes travel in once copied: text, a list of byte values, hex,
  // base64 with or without its padding.
  private def contentLeaks(text: String, marker: String = CONTENT): List[String] = {
    val bytes = marker.getBytes(StandardCharsets.UTF_8)
    val flat = text.replaceAll("\\\\s+", "")
    val hex = bytes.map(b => String.format("%02x", I(b & 0xff))).mkString
    List(
      ("text", text.contains(marker)),
      ("byte values", flat.contains(bytes.mkString(","))),
      ("hex", flat.toLowerCase(java.util.Locale.ROOT).contains(hex)),
      ("base64", flat.contains(b64(marker).replace("=", ""))),
    ).filter(f => f._2).map(f => f._1)
  }

  // The SDK's own objects print their data, not a class name, so a raw spec
  // handed back with clean off shows what it holds. Bytes print as their
  // values wherever they sit, which is how a serialiser shows them.
  private def plain(v: Object): Object = v match {
    case s: Spec => om("method" -> s.method, "url" -> s.url, "path" -> s.path,
      "headers" -> s.headers, "query" -> s.query, "body" -> plain(s.body))
    case r: Result => om("status" -> I(r.status), "headers" -> r.headers,
      "body" -> r.body, "resdata" -> r.resdata)
    case r: Response => om("status" -> I(r.status), "headers" -> r.headers,
      "body" -> plain(r.body))
    case e: SdkEntity => e.data()
    case b: Array[Byte] =>
      val out = new ArrayList[Object]()
      b.foreach(x => out.add(I(x.toInt)))
      out
    case m: JMap[_, _] =>
      val out = new LinkedHashMap[String, Object]()
      m.asInstanceOf[JMap[Object, Object]].forEach((k, x) => out.put(String.valueOf(k), plain(x)))
      out
    case l: JList[_] =>
      val out = new ArrayList[Object]()
      l.asInstanceOf[JList[Object]].forEach(x => out.add(plain(x)))
      out
    case _ => v
  }

  private def stack(err: Throwable): String = {
    val sw = new StringWriter()
    err.printStackTrace(new PrintWriter(sw))
    sw.toString
  }

  private def surfaces(name: String, v: Object): List[Sink] = {
    val out = new ArrayList[Sink]()
    def push(kind: String)(fn: => String): Unit =
      try out.add(new Sink(name + ":" + kind, fn))
      catch { case _: Throwable => }
    push("json") { Struct.jsonify(plain(v)) }
    push("string") { String.valueOf(v) }
    v match {
      case t: Throwable =>
        push("message") { if (t.getMessage == null) "" else t.getMessage }
        push("stack") { stack(t) }
      case _ =>
    }
    v match {
      case e: SdkError =>
        push("map") { Struct.jsonify(plain(e.toMap())) }
        push("spec") { Struct.jsonify(plain(e.spec)) }
        push("result") { Struct.jsonify(plain(e.result)) }
      case _ =>
    }
    v match {
      case c: Context => push("record") { Struct.jsonify(plain(c.toMap())) }
      case _ =>
    }
    out.toArray(new Array[Sink](0)).toList
  }

  private def collect(sinks: ArrayList[Sink], name: String, v: Object): Unit =
    surfaces(name, v).foreach(s => sinks.add(s))

  // Captures the serialised context from inside the pipeline: what a hook
  // author would hand to a logger.
  final class CaptureFeature(sinks: ArrayList[Sink]) extends BaseFeature("capture", "0.0.1", true) {
    override def preRequest(ctx: Context): Unit = collect(sinks, "ctx@PreRequest", ctx)
    override def preResponse(ctx: Context): Unit = collect(sinks, "ctx@PreResponse", ctx)
    override def preUnexpected(ctx: Context): Unit = collect(sinks, "ctx@PreUnexpected", ctx)
  }

  // A feature that throws from inside the pipeline, quoting the request it
  // saw: a plain Exception, which is not a RuntimeException. makeError fires
  // PreUnexpected, so what the unexpected variant throws there escapes it.
  final class ThrowFeature(unexpected: Boolean) extends BaseFeature("throwhook", "0.0.1", true) {
    private def saw(ctx: Context): Exception = new Exception("hook saw " + Struct.jsonify(plain(ctx.spec)))
    override def preResponse(ctx: Context): Unit = throw saw(ctx)
    override def preUnexpected(ctx: Context): Unit = if (unexpected) throw saw(ctx)
  }

  // A stream that fails while the caller iterates it, quoting a credential.
  final class StreamThrowFeature extends BaseFeature("streamthrow", "0.0.1", true) {
    override def preDone(ctx: Context): Unit = {
      val failing: Supplier[java.util.Iterator[Object]] = () => new java.util.Iterator[Object] {
        override def hasNext: Boolean = throw new RuntimeException("stream saw " + CANARY_CREDENTIAL)
        override def next(): Object = throw new NoSuchElementException()
      }
      ctx.result.stream = failing
    }
  }

  // A stream that succeeds, yielding the result's items.
  final class StreamOkFeature extends BaseFeature("streamok", "0.0.1", true) {
    override def preDone(ctx: Context): Unit = {
      val items = new ArrayList[Object]()
      ctx.result.resdata match {
        case l: JList[_] => l.forEach(item => items.add(item.asInstanceOf[Object]))
        case null =>
        case other => items.add(other)
      }
      val ok: Supplier[java.util.Iterator[Object]] = () => items.iterator()
      ctx.result.stream = ok
    }
  }

  final class Scenario(val name: String, val respond: (String, JMap[String, Object]) => Object)

  private def response(status: Int, data: Object, headers: JMap[String, Object]): JMap[String, Object] = {
    val h = new LinkedHashMap[String, Object]()
    h.put("content-type", "application/json")
    if (headers != null) h.putAll(headers)
    val js: Supplier[Object] = () => data
    val out = new LinkedHashMap[String, Object]()
    out.put("status", I(status))
    out.put("statusText", if (status < 400) "OK" else "ERR")
    out.put("headers", h)
    out.put("json", js)
    out.put("body", Struct.jsonify(data))
    out
  }

  private val SCENARIOS: List[Scenario] = List(
    new Scenario("ok", (_, _) => response(200, om("id" -> "i1", "name" -> "n1"),
      om("x-session-token" -> "RESP-TOKEN-a1b2c3d4e5"))),
    new Scenario("notfound", (_, _) => response(404, om("error" -> "no such record"), null)),
    new Scenario("server", (_, _) => response(500, om("error" -> "boom"), null)),
    new Scenario("transport", (url, _) =>
      throw new RuntimeException("socket hang up (URL was: \\"" + url + "\\")")),
    new Scenario("notjson", (_, _) => {
      val js: Supplier[Object] = () => null
      om("status" -> I(200), "statusText" -> "OK",
        "headers" -> new LinkedHashMap[String, Object](), "json" -> js, "body" -> "<html>")
    }),
  )

  // A response under the type it declares, as the default transport hands one
  // on: read into text, and marked where that did not parse.
  private def textScenario(name: String, status: Int, ctype: String, text: String): Scenario = {
    val parsed = Json.parseOrNull(text)
    val js: Supplier[Object] = () => parsed
    new Scenario(name, (_, _) =>
      om("status" -> I(status), "statusText" -> (if (status < 400) "OK" else "ERR"),
        "headers" -> om("content-type" -> ctype), "json" -> js, "body" -> text,
        "unreadable" -> B(parsed == null)))
  }

  private def bytesScenario(status: Int, ctype: String): Scenario =
    textScenario("bytes", status, ctype, RESPONSE)

  // Offline, as every generated suite is: test mode resolves a required
  // server variable to test-<name>, and with the test feature off the
  // scenario's own transport answers.
  private def offline(opts: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object](opts)
    if (hasFeature("test")) {
      val feature = new LinkedHashMap[String, Object]()
      val was = Helpers.toMapAny(opts.get("feature"))
      if (was != null) feature.putAll(was)
      val test = new LinkedHashMap[String, Object]()
      test.put("active", B(false))
      val had = Helpers.toMapAny(feature.get("test"))
      if (had != null) test.putAll(had)
      feature.put("test", test)
      out.put("feature", feature)
    }
    out.put("test", om("active" -> B(true)))
    out
  }

  // A client the sweep cannot build leaves nothing swept: a harness error, not
  // a leak.
  private def construct(opts: JMap[String, Object]): ${SDK} =
    try SdkTestSupport.extendedClient(offline(opts))
    catch {
      case e: RuntimeException => throw new IllegalStateException(
        "clean harness: the client could not be constructed, so nothing was swept: " + e.getMessage, e)
    }

  // A signing scheme places no credential in the request: its signature is
  // written on the transport's own copy, which no diagnostic reads.
  private lazy val signs: Boolean = {
    val sdk = construct(SdkTestSupport.credential(CANARY_CREDENTIAL, CANARY_SECRET))
    val name = Struct.getpath(SdkTestSupport.atHome(sdk.options()), java.util.List.of("auth", "scheme"))
    SdkTestSupport.sets().find(s => name != null && name == s.get("name")) match {
      case Some(set) => OptionUtility.setSchemes(set).forall(s => "hmac" == s.get("kind"))
      case None => false
    }
  }

  // Every diagnostic feature this SDK ships, each with a capturing sink.
  private def diagnostics(sinks: ArrayList[Sink]): JMap[String, Object] = {
    def capture(name: String): Consumer[Object] = (rec: Object) => collect(sinks, name, rec)

    val feature = new LinkedHashMap[String, Object]()
    if (hasFeature("log")) {
      val logger = Logger.getLogger("clean-sweep-" + System.nanoTime())
      logger.setUseParentHandlers(false)
      logger.setLevel(Level.ALL)
      logger.addHandler(new Handler() {
        override def publish(record: LogRecord): Unit = collect(sinks, "log", record.getMessage)
        override def flush(): Unit = {}
        override def close(): Unit = {}
      })
      feature.put("log", om("active" -> B(true), "logger" -> logger))
    }
    if (hasFeature("debug")) feature.put("debug", om("active" -> B(true), "trace" -> B(true), "sink" -> capture("debug")))
    if (hasFeature("audit")) feature.put("audit", om("active" -> B(true), "sink" -> capture("audit")))
    if (hasFeature("telemetry")) feature.put("telemetry", om("active" -> B(true), "exporter" -> capture("telemetry")))
    if (hasFeature("cost")) feature.put("cost", om("active" -> B(true), "sink" -> capture("cost")))
    if (hasFeature("metrics")) feature.put("metrics", om("active" -> B(true)))
    if (hasFeature("clienttrack")) feature.put("clienttrack", om("active" -> B(true)))
    feature
  }

  private def makeSdk(scenario: Scenario, sinks: ArrayList[Sink], cleanopts: JMap[String, Object],
      extra: BaseFeature = null, auth: JMap[String, Object] = null): ${SDK} = {
    val feature = diagnostics(sinks)

    val clean = new LinkedHashMap[String, Object]()
    clean.put("values", VALUES)
    if (cleanopts != null) clean.putAll(cleanopts)

    val fetcher: (Context, String, JMap[String, Object]) => Object =
      (_, url, fetchdef) => scenario.respond(url, fetchdef)

    val opts = SdkTestSupport.credential(CANARY_CREDENTIAL, CANARY_SECRET)
    for ((id, value) <- RECORDS) SdkTestSupport.place(opts, SdkTestSupport.settingPath(id), value)
    opts.put("headers", om("X-Custom-Token" -> CANARY_HEADER))
    opts.put("clean", clean)
    opts.put("feature", feature)
    val extend = SdkTestSupport.jl(new CaptureFeature(sinks))
    if (extra != null) extend.add(extra)
    opts.put("extend", extend)
    opts.put("utility", om("fetcher" -> fetcher))
    if (auth != null) opts.put("auth", auth)
    construct(opts)
  }

  final class Target(val accessor: Method, val op: String, val matchArgs: JMap[String, Object],
      val point: Object = null) {
    // The type the point it was found by declares for a raw body.
    val media: Object = Struct.getprop(Struct.getprop(point, "body"), "media", null)

    // The same operation passing more data, as an upload passes its body.
    def withData(data: JMap[String, Object]): Target = {
      val more = new LinkedHashMap[String, Object](matchArgs)
      more.putAll(data)
      new Target(accessor, op, more, point)
    }
  }

  private def accessors(): List[Method] =
    classOf[${SDK}].getMethods.toList
      .filter(m => classOf[SdkEntity].isAssignableFrom(m.getReturnType) &&
        m.getParameterCount == 1 && Modifier.isPublic(m.getModifiers))
      .sortBy(m => m.getName)

  private def entityOf(sdk: ${SDK}, m: Method): SdkEntity =
    try m.invoke(sdk, Array[Object](null)*) match {
      case e: SdkEntity => e
      case _ => null
    }
    catch { case _: Throwable => null }

  private def call(ent: SdkEntity, op: String, matchArgs: JMap[String, Object],
      ctrl: JMap[String, Object]): Object = {
    val args = new LinkedHashMap[String, Object](matchArgs)
    op match {
      case "list" => ent.list(args, ctrl)
      case "load" => ent.load(args, ctrl)
      case "create" => ent.create(args, ctrl)
      case "update" => ent.update(args, ctrl)
      case "patch" => ent.patch(args, ctrl)
      case "remove" => ent.remove(args, ctrl)
      case _ => throw new IllegalArgumentException("no such op: " + op)
    }
  }

  // Every path parameter an op's points declare, filled in.
  private def filled(opdef: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    Struct.getprop(opdef, "points") match {
      case points: JList[_] =>
        points.forEach { point =>
          Struct.getpath(point, java.util.List.of("args", "params")) match {
            case ps: JList[_] =>
              ps.forEach { p =>
                Struct.getprop(p, "name") match { case n: String => out.put(n, "p1"); case _ => }
              }
            case _ =>
          }
          Struct.getprop(Struct.getprop(point, "select"), "exist") match {
            case keys: JList[_] => keys.toArray.foreach(k => out.putIfAbsent(String.valueOf(k), "p1"))
            case _ =>
          }
        }
      case _ =>
    }
    out
  }

  // The first operation that completes against a plain 200: with no
  // arguments, else with every path parameter its points declare filled in.
  // With data asked for, the first whose answer the SDK reads.
  private def usableOp(data: Boolean): Target = {
    val plainFetch: (Context, String, JMap[String, Object]) => Object =
      (_, _, _) => response(200, om("id" -> "i1"), null)
    val plain = construct(SdkTestSupport.merge(SdkTestSupport.credential(CANARY_CREDENTIAL),
      om("utility" -> om("fetcher" -> plainFetch))))
    val entities = Helpers.toMapAny(Config.sharedConfig().get("entity"))
    if (entities == null) return null
    val rank = Map("list" -> 0, "load" -> 1)
    var found: Target = null
    val mit = accessors().iterator
    while (found == null && mit.hasNext) {
      val m = mit.next()
      val inst = entityOf(plain, m)
      val ecfg = if (inst == null) null else Helpers.toMapAny(entities.get(inst.getName()))
      val opmap = if (ecfg == null) null else Helpers.toMapAny(ecfg.get("op"))
      val ops =
        if (opmap == null) Nil
        else opmap.keySet().toArray.toList.map(k => String.valueOf(k))
          .filter(op => !data || !RAW_ANSWERS.contains(inst.getName() + "." + op)).sortBy(op => rank.getOrElse(op, 2))
      val oit = ops.iterator
      while (found == null && oit.hasNext) {
        val op = oit.next()
        val matches = List(new LinkedHashMap[String, Object](), filled(Helpers.toMapAny(opmap.get(op))))
        val kit = matches.iterator
        while (found == null && kit.hasNext) {
          val matchArgs = kit.next()
          try {
            call(entityOf(plain, m), op, matchArgs, null)
            found = new Target(m, op, matchArgs)
          }
          catch { case _: Throwable => }
        }
      }
    }
    found
  }

  private val NO_OP = "no operation of this SDK completes against a plain 200; nothing to sweep"

  // The first operation with a point that is wanted, with every path
  // parameter of that point filled in.
  private def pointOp(wanted: (Object, String) => Boolean): Target = {
    val client = construct(SdkTestSupport.credential(CANARY_CREDENTIAL))
    val entities = Helpers.toMapAny(Config.sharedConfig().get("entity"))
    if (entities == null) return null
    var found: Target = null
    val mit = accessors().iterator
    while (found == null && mit.hasNext) {
      val m = mit.next()
      val inst = entityOf(client, m)
      val ecfg = if (inst == null) null else Helpers.toMapAny(entities.get(inst.getName()))
      val opmap = if (ecfg == null) null else Helpers.toMapAny(ecfg.get("op"))
      val ops =
        if (opmap == null) Nil
        else opmap.keySet().toArray.toList.map(k => String.valueOf(k)).sorted
      val oit = ops.iterator
      while (found == null && oit.hasNext) {
        val op = oit.next()
        Struct.getprop(opmap.get(op), "points") match {
          case points: JList[_] =>
            val pit = points.asInstanceOf[JList[Object]].iterator()
            while (found == null && pit.hasNext) {
              val point = pit.next()
              if (wanted(point, op)) {
                val matchArgs = filled(om("points" -> SdkTestSupport.jl(point)))
                val action = Struct.getprop(Struct.getprop(point, "select"), "$action", null)
                if (action != null) matchArgs.put("$action", action)
                found = new Target(m, op, matchArgs, point)
              }
            }
          case _ =>
        }
      }
    }
    found
  }

  // A write that sends a raw body the model marks binary.
  private def binaryOp(): Target = pointOp { (point, op) =>
    val body = Struct.getprop(point, "body")
    List("create", "patch", "update").contains(op) && "raw" == Struct.getprop(body, "kind") &&
      java.lang.Boolean.TRUE == Struct.getprop(body, "binary")
  }

  // One whose answer hands out a link to a file.
  private def linkOp(): Target = pointOp((point, _) => Struct.getprop(point, "links").isInstanceOf[JList[?]])

  // Generated: why no body of bytes is swept, "" where a write sends one, and
  // why no answer is.
  private val NO_BODY = "${scalastr(skips.body)}"
  private val NO_ANSWER = "${scalastr(skips.answer)}"

  // Generated: the operations that answer a plain call with text or bytes.
  private val RAW_ANSWERS = Set[String](${skips.raw.map((name) => '"' + scalastr(name) + '"').join(', ')})

  // Skips a sweep of a body of bytes, where no write sends one.
  private def skipBody(rep: SdkTestReport, name: String): Unit = {
    rep.check(name + ".reached", NO_BODY.nonEmpty,
      "a write of this SDK sends a binary body, and no accessor reaches it")
    println("SKIP " + name + ": " + NO_BODY)
  }

  private val NO_LINK = "no answer of this SDK hands out a link to a file; nothing to sweep"

  // The entity that a call resolves to is the caller's data, not a diagnostic.
  private def withoutResult(sinks: ArrayList[Sink]): List[Sink] =
    sinks.toArray(new Array[Sink](0)).toList.filter(s => !s.name.startsWith("result:"))

  // What the transport was handed, as text.
  private def sentText(body: Object): String = body match {
    case b: Array[Byte] => new String(b, StandardCharsets.UTF_8)
    case s: InputStream => new String(s.readAllBytes(), StandardCharsets.UTF_8)
    case other => String.valueOf(other)
  }

  private def bodyOf(record: Object): Object = {
    val m = Helpers.toMapAny(record)
    if (m == null) null else m.get("body")
  }

  private def drive(sdk: ${SDK}, target: Target, ctrl: JMap[String, Object], sinks: ArrayList[Sink]): Throwable = {
    // A caller may keep the record it passed rather than read ctrl's entry.
    val held = if (ctrl == null) null else ctrl.get("explain")
    val entity = entityOf(sdk, target.accessor)
    var out: Object = null
    var err: Throwable = null
    try out = call(entity, target.op, target.matchArgs, ctrl)
    catch { case e: Throwable => err = e }
    if (err != null) collect(sinks, "error", err)
    if (out != null) collect(sinks, "result", out)
    // Raw, as a caller copying the match into another query reads it.
    if (entity != null) collect(sinks, "match", entity.matchArgs())
    val explain = if (ctrl == null) null else ctrl.get("explain")
    if (explain != null) collect(sinks, "explain", explain)
    if (held != null && !(held eq explain)) collect(sinks, "explain:held", held)
    err
  }

  private def sweep(rep: SdkTestReport): Unit = {
    val target = usableOp(false)
    if (target == null) {
      println("SKIP clean-no-credential-leaves-the-sdk: " + NO_OP)
      return
    }

    val sinks = new ArrayList[Sink]()
    val errors = new LinkedHashMap[String, Throwable]()
    val explains = new LinkedHashMap[String, JMap[String, Object]]()

    for (scenario <- SCENARIOS) {
      for (variant <- List("throw", "explain", "nothrow")) {
        val sdk = makeSdk(scenario, sinks, null)
        val ctrl: JMap[String, Object] = variant match {
          case "throw" => null
          case "explain" => om("explain" -> new LinkedHashMap[String, Object]())
          case _ => om("throw" -> B(false), "explain" -> new LinkedHashMap[String, Object]())
        }
        val err = drive(sdk, target, ctrl, sinks)
        val key = scenario.name + "/" + variant
        if (err != null) errors.put(key, err)
        val explain = if (ctrl == null) null else Helpers.toMapAny(ctrl.get("explain"))
        if (explain != null) explains.put(key, explain)
        collect(sinks, "sdk", sdk)
      }
    }

    // A name given at run time replaces the declared one: the match leaves
    // out whichever name prepareAuth placed. A set of several schemes takes
    // no name.
    if (OptionUtility.setSchemes(SdkTestSupport.setOf()).size < 2) {
      drive(makeSdk(SCENARIOS.head, sinks, null, auth = om("name" -> "zzcred")), target, null, sinks)
    }

    // A credential mistyped as a map is rejected by validation, whose message
    // quotes the value it rejected; with and without a clean block.
    for (cleanblock <- if (KEYS.isEmpty) Nil else List(om("clean" -> om("values" -> SdkTestSupport.jl(CANARY_VALUE))), om())) {
      val rejected =
        try {
          new ${SDK}(SdkTestSupport.atPath(offline(SdkTestSupport.merge(
            SdkTestSupport.credential(om("value" -> CANARY_CREDENTIAL)), cleanblock))))
          null
        }
        catch { case e: RuntimeException => e }
      rep.check("clean.mistyped", rejected != null, "a credential mistyped as a map should be rejected")
      if (rejected != null) collect(sinks, "rejected", rejected)
    }

    // A number is registered as the text the refusal quotes it in.
    for (number <- if (KEYS.isEmpty) Nil else List[Any](918273645, 0.00005)) {
      val said =
        try {
          new ${SDK}(SdkTestSupport.atPath(offline(SdkTestSupport.credential(number.asInstanceOf[Object]))))
          "accepted"
        }
        catch { case e: RuntimeException => String.valueOf(e.getMessage) }
      rep.check("clean.numbered", said.contains(MASK) && !said.matches("(?is).*(918273645|5.0e-5|0.00005).*"),
        "a numeric credential: " + said)
    }

    // An exception a feature hook throws, quoting the request, skips makeError.
    for (unexpected <- List(false, true)) {
      val hooked = makeSdk(SCENARIOS.head, sinks, null, new ThrowFeature(unexpected))
      val hookerr = drive(hooked, target, om("explain" -> new LinkedHashMap[String, Object]()), sinks)
      rep.check("clean.hook-throws", hookerr != null, "the throwing hook should fail the operation")
    }

    // Iterating a stream runs inside the same catch path as the operation,
    // and the explain record the caller passed is cleaned however it ends.
    for ((name, extra) <- List[(String, BaseFeature)](
        ("stream", new StreamThrowFeature()), ("stream-ok", new StreamOkFeature()), ("stream-plain", null))) {
      val streaming = entityOf(makeSdk(SCENARIOS.head, sinks, null, extra), target.accessor)
      val explain = new LinkedHashMap[String, Object]()
      var streamerr: Throwable = null
      try streaming.stream(target.op, om("reqmatch" -> new LinkedHashMap[String, Object](target.matchArgs)),
        om("ctrl" -> om("explain" -> explain))).foreach(_ => ())
      catch { case e: Throwable => streamerr = e }
      rep.check("clean." + name + ".throws", ("stream" == name) == (streamerr != null),
        name + ": only the failing stream throws")
      if (streamerr != null) collect(sinks, name, streamerr)
      rep.check("clean." + name + ".explain", !explain.isEmpty, name + ": the explain record was not filled")
      collect(sinks, name + ":explain", explain)
    }

    // The raw path returns its failure rather than throwing it.
    val raw = makeSdk(SCENARIOS(3), sinks, null).direct(om("path" -> "raw"))
    rep.check("clean.direct-fails", java.lang.Boolean.FALSE == raw.get("ok") && raw.get("err") != null,
      "a transport failure should fail direct()")
    collect(sinks, "direct", raw.get("err"))

    // A registered value used as a map key is masked; keys that mask alike
    // are kept apart.
    val probe = makeSdk(SCENARIOS.head, sinks, null)
    val named = Helpers.toMapAny(probe.getUtility().clean(probe.getRootCtx(),
      om(CANARY_VALUE -> I(1), CANARY_HEADER -> I(2), "plain" -> I(3))))
    collect(sinks, "named", named)

    // An error's code is cleaned like its message.
    val coded = probe.getUtility().clean(probe.getRootCtx(), new SdkError("code_" + CANARY_VALUE, "coded", null))
    collect(sinks, "coded", coded)

    // The clean registry holds every credential in plain form, and is no option.
    val held = SdkTestSupport.atHome(construct(SdkTestSupport.credential(CANARY_CREDENTIAL)).options())
    val helddump = dump(held)
    if (KEYS.nonEmpty) rep.check("clean.options-credential",
      CANARY_CREDENTIAL == OptionUtility.walk(held, KEYS.head), "options() lost the caller's credential")
    rep.check("clean.options-registry",
      leaks(helddump.replaceFirst(java.util.regex.Pattern.quote(CANARY_CREDENTIAL), "")).isEmpty,
      "options() carries a credential beyond the option the caller set: " + helddump)

    val all = sinks.toArray(new Array[Sink](0)).toList
    val leaked = all.map(s => (s.name, leaks(s.text))).filter(l => l._2.nonEmpty)

    println("clean: swept " + all.size + " surface(s), " + leaked.size + " leak(s)")
    println("clean: " + RECORDS.size + " other credential record(s) carried a canary" +
      (if (RECORDS.isEmpty) "" else ": " + RECORDS.map(r => SdkTestSupport.pathOf(r._1)).mkString(", ")))

    rep.check("clean.no-leak", leaked.isEmpty, "credential leaked through: " +
      leaked.map(l => l._1 + " [" + l._2.mkString(", ") + "]").mkString("; "))

    // The positive half: the slot the credential travelled in is masked,
    // and an unregistered token in a response header is masked by name.
    val notfound = errors.get("notfound/throw")
    rep.check("clean.404-throws", notfound != null, "the 404 scenario must throw")
    notfound match {
      case nf: SdkError =>
        rep.eqI("clean.404-status", 404, nf.status)
        val specm = Helpers.toMapAny(nf.spec)
        val spec = if (specm == null) new LinkedHashMap[String, Object]() else specm
        if (!AUTH_SUPPRESSED && !signs) {
          if ("query" == AUTH_WHERE) {
            rep.eq("clean.query-masked", MASK, header(spec.get("query"), AUTH_NAME))
          } else if ("cookie" == AUTH_WHERE) {
            val cookie = String.valueOf(header(spec.get("headers"), "cookie"))
            rep.check("clean.cookie-masked", cookie.contains(MASK), "cookie: " + cookie)
          } else {
            val cred = String.valueOf(header(spec.get("headers"), AUTH_NAME))
            rep.check("clean.header-masked", cred.endsWith(MASK), AUTH_NAME + ": " + cred)
          }
        }
        rep.eq("clean.custom-header-masked", MASK, header(spec.get("headers"), "x-custom-token"))
      case other =>
        rep.fail("clean.404-sdkerror", "the 404 scenario should throw an SdkError, got " + other)
    }

    val explained = explains.get("ok/explain")
    val result = if (explained == null) null else Helpers.toMapAny(explained.get("result"))
    rep.check("clean.explain-result", result != null, "the explain record should carry the result")
    if (result != null) {
      rep.eq("clean.response-header-masked", MASK, header(result.get("headers"), "x-session-token"))
    }

    rep.eq("clean.map-keys", om(MASK -> I(1), (MASK + "#1") -> I(2), "plain" -> I(3)), named)
    coded match {
      case e: SdkError => rep.eq("clean.code-masked", "code_" + MASK, e.code)
      case other => rep.fail("clean.code-sdkerror", "clean should return the SdkError, got " + other)
    }
  }

  private def sensitivity(rep: SdkTestReport): Unit = {
    val target = usableOp(false)
    if (target == null) {
      println("SKIP clean-the-sweep-can-see-a-leak: " + NO_OP)
      return
    }

    val sinks = new ArrayList[Sink]()
    val sdk = makeSdk(SCENARIOS(1), sinks, om("active" -> B(false)))
    val err = drive(sdk, target, null, sinks)
    rep.check("clean.off.throws", err != null, "the 404 scenario must throw")

    // Explaining a failure must not cost it its error.
    val explained = drive(makeSdk(SCENARIOS(1), new ArrayList[Sink](), om("active" -> B(false))), target,
      om("explain" -> new LinkedHashMap[String, Object]()), new ArrayList[Sink]())
    val errmsg = if (err == null) null else err.getMessage
    val explainedmsg = if (explained == null) null else explained.getMessage
    rep.check("clean.off.explain-keeps-error", errmsg == explainedmsg,
      "with clean off, explain lost the error: expected " + errmsg + ", got " + explainedmsg)

    val leaked = sinks.toArray(new Array[Sink](0)).toList.filter(s => leaks(s.text).nonEmpty)
    rep.check("clean.off.shows-canary", leaked.nonEmpty,
      "with clean off, nothing showed the canary: the sweep is blind")

    if (!AUTH_SUPPRESSED && !signs) err match {
      case e: SdkError =>
        val text = Struct.jsonify(plain(e.spec))
        // Of two schemes that share a name, only the later one's value goes out.
        val held = List(CANARY_CREDENTIAL, CANARY_SECRET, b64(CANARY_CREDENTIAL + ":" + CANARY_SECRET)) ++
          RECORDS.map(_._2)
        rep.check("clean.off.raw-spec", held.exists(v => text.contains(v)),
          "the raw spec should carry the credential when clean is off")
      case _ =>
    }
  }

  private def contentSweep(rep: SdkTestReport): Unit = {
    val target = binaryOp()
    if (target == null) {
      skipBody(rep, "clean-no-body-of-bytes-leaves-the-sdk")
      return
    }

    val sinks = new ArrayList[Sink]()
    val sent = new LinkedHashMap[String, Object]()
    val errors = new LinkedHashMap[String, Throwable]()
    val explains = new LinkedHashMap[String, JMap[String, Object]]()

    for ((carrier, make) <- CARRIERS) {
      for (scenario <- SCENARIOS.take(4)) {
        for (variant <- List("throw", "explain", "nothrow")) {
          val key = carrier + "/" + scenario.name + "/" + variant
          // The transport is where the bytes are meant to arrive, whole.
          val seen = new Scenario(scenario.name, (url, fetchdef) => {
            sent.put(key, fetchdef.get("body"))
            scenario.respond(url, fetchdef)
          })
          val sdk = makeSdk(seen, sinks, null)
          val ctrl: JMap[String, Object] = variant match {
            case "throw" => null
            case "explain" => om("explain" -> new LinkedHashMap[String, Object]())
            case _ => om("throw" -> B(false), "explain" -> new LinkedHashMap[String, Object]())
          }
          val err = drive(sdk, target.withData(om("$body" -> make())), ctrl, sinks)
          if (err != null) errors.put(key, err)
          val explain = if (ctrl == null) null else Helpers.toMapAny(ctrl.get("explain"))
          if (explain != null) explains.put(key, explain)
          collect(sinks, "sdk", sdk)
        }
      }
    }

    val all = sinks.toArray(new Array[Sink](0)).toList
    val leaked = all.map(s => (s.name, contentLeaks(s.text))).filter(l => l._2.nonEmpty)

    println("clean: content swept " + all.size + " surface(s), " + leaked.size + " leak(s)")

    rep.check("clean.content.no-leak", leaked.isEmpty, "a body of bytes leaked through: " +
      leaked.map(l => l._1 + " [" + l._2.mkString(", ") + "]").mkString("; "))

    // The positive half: where the body was, what describes it now is, and
    // the request is untouched. A stream is read into bytes before the
    // request is built, so its body is described as bytes too.
    val desc = om("binary$" -> "bytes", "size" -> I(CONTENT_BYTES.length), "type" -> target.media)
    for ((carrier, _) <- CARRIERS) {
      val name = "clean.content." + carrier
      rep.eq(name + ".sent", CONTENT, sentText(sent.get(carrier + "/notfound/throw")))
      errors.get(carrier + "/notfound/throw") match {
        case failed: SdkError =>
          rep.eq(name + ".thrown-spec", desc, bodyOf(failed.spec))
          val live = if (failed.ctx == null || failed.ctx.spec == null) null else failed.ctx.spec.body
          rep.eq(name + ".live-request", CONTENT, sentText(live))
        case other =>
          rep.fail(name + ".sdkerror", "the 404 scenario should throw an SdkError, got " + other)
      }
      val explained = explains.get(carrier + "/ok/explain")
      rep.check(name + ".explained", explained != null, "the explain record is missing")
      if (explained != null) {
        rep.eq(name + ".explain-spec", desc, bodyOf(explained.get("spec")))
        // The explained fetch keeps the size of what was sent, never the body.
        val fetched = Helpers.toMapAny(explained.get("fetchdef"))
        rep.check(name + ".explain-fetch", fetched != null && !fetched.containsKey("body"),
          "the explained fetch keeps the body: " + fetched)
        if (fetched != null) rep.eq(name + ".explain-fetch-size", I(CONTENT_BYTES.length), fetched.get("bodySize"))
      }
    }

    // By type, wherever it sits and whatever the operation: a stream is
    // described without being read, and a sensitive name still masks.
    val bytes = om("binary$" -> "bytes", "size" -> I(CONTENT_BYTES.length))
    val probe = makeSdk(SCENARIOS.head, new ArrayList[Sink](), null)
    val unread = new ByteArrayInputStream(CONTENT_BYTES)
    rep.eq("clean.content.by-type",
      om("upload" -> om("binary$" -> "stream"), "parts" -> SdkTestSupport.jl(bytes), "token" -> MASK),
      probe.getUtility().clean(probe.getRootCtx(), om("upload" -> unread,
        "parts" -> SdkTestSupport.jl(CONTENT_BYTES.clone()), "token" -> CONTENT_BYTES.clone())))
    rep.eqI("clean.content.stream-unread", CONTENT_BYTES.length, unread.available())

    // An error is cleaned in place, and what it holds is described.
    val held = new SdkError("held", "upload failed", null)
    held.spec = om("body" -> CONTENT_BYTES.clone())
    held.result = CONTENT_BYTES.clone()
    rep.check("clean.content.error-in-place",
      probe.getUtility().clean(probe.getRootCtx(), held) eq held, "clean should return the error it was given")
    rep.eq("clean.content.error-spec", om("body" -> bytes), held.spec)
    rep.eq("clean.content.error-result", bytes, held.result)

    // By the model: the body is described wherever it sits in what is
    // cleaned, other text stays, and a string cleaned alone stays a string.
    errors.get("String/notfound/throw") match {
      case failed: SdkError if failed.ctx != null =>
        val opctx = failed.ctx
        rep.eq("clean.content.by-model", om("held" -> SdkTestSupport.jl(desc), "note" -> "kept"),
          opctx.utility.clean(opctx, om("held" -> SdkTestSupport.jl(CONTENT), "note" -> "kept")))
        rep.eq("clean.content.string-stays", CONTENT, opctx.utility.clean(opctx, CONTENT))
      case other =>
        rep.fail("clean.content.by-model", "the string carrier should fail with its context, got " + other)
    }
    rep.eq("clean.content.text-stays", om("held" -> CONTENT),
      probe.getUtility().clean(probe.getRootCtx(), om("held" -> CONTENT)))
  }

  private def contentSensitivity(rep: SdkTestReport): Unit = {
    val target = binaryOp()
    if (target == null) {
      skipBody(rep, "clean-the-sweep-can-see-a-body")
      return
    }

    for ((carrier, make) <- CARRIERS) {
      val sinks = new ArrayList[Sink]()
      val sdk = makeSdk(SCENARIOS(1), sinks, om("active" -> B(false)))
      val err = drive(sdk, target.withData(om("$body" -> make())), null, sinks)
      rep.check("clean.content.off." + carrier + ".throws", err != null,
        carrier + ": the 404 scenario must throw")
      val leaked = sinks.toArray(new Array[Sink](0)).toList.filter(s => contentLeaks(s.text).nonEmpty)
      rep.check("clean.content.off." + carrier + ".shows-bytes", leaked.nonEmpty,
        carrier + ": with clean off, nothing showed the bytes: the sweep is blind")
    }
  }

  private def responseSweep(rep: SdkTestReport): Unit = {
    val target = usableOp(true)
    if (target == null) {
      println("SKIP clean-no-response-of-bytes-leaves-the-sdk: " + NO_ANSWER)
      return
    }

    val sinks = new ArrayList[Sink]()
    val errors = new LinkedHashMap[String, Throwable]()

    for (status <- List(200, 404, 500)) {
      for (variant <- List("throw", "explain", "nothrow")) {
        val sdk = makeSdk(bytesScenario(status, "audio/wav"), sinks, null)
        val ctrl: JMap[String, Object] = variant match {
          case "throw" => null
          case "explain" => om("explain" -> new LinkedHashMap[String, Object]())
          case _ => om("throw" -> B(false), "explain" -> new LinkedHashMap[String, Object]())
        }
        val err = drive(sdk, target, ctrl, sinks)
        if (err != null) errors.put(status.toString + "/" + variant, err)
        collect(sinks, "sdk", sdk)
      }
    }

    val all = sinks.toArray(new Array[Sink](0)).toList
    val leaked = all.map(s => (s.name, contentLeaks(s.text, RESPONSE))).filter(l => l._2.nonEmpty)

    println("clean: response swept " + all.size + " surface(s), " + leaked.size + " leak(s)")

    rep.check("clean.response.no-leak", leaked.isEmpty, "a response of bytes leaked through: " +
      leaked.map(l => l._1 + " [" + l._2.mkString(", ") + "]").mkString("; "))

    // The failure still names what it could not read.
    errors.get("200/throw") match {
      case failed: SdkError =>
        rep.eq("clean.response.code", "response_content_type", failed.code)
        rep.check("clean.response.names-type", String.valueOf(failed.getMessage).contains("audio/wav"),
          "the error does not name the type: " + failed.getMessage)
      case other =>
        rep.fail("clean.response.sdkerror", "a response of bytes must fail the operation, got " + other)
    }
  }

  private def responseSensitivity(rep: SdkTestReport): Unit = {
    val target = usableOp(true)
    if (target == null) {
      println("SKIP clean-the-sweep-can-see-a-response: " + NO_ANSWER)
      return
    }

    val sinks = new ArrayList[Sink]()
    val sdk = makeSdk(bytesScenario(200, "audio/wav"), sinks, om("active" -> B(false)))
    val err = drive(sdk, target, null, sinks)
    rep.check("clean.response.off.throws", err != null, "a response of bytes must fail the operation")
    val leaked =
      sinks.toArray(new Array[Sink](0)).toList.filter(s => contentLeaks(s.text, RESPONSE).nonEmpty)
    rep.check("clean.response.off.shows-bytes", leaked.nonEmpty,
      "with clean off, nothing showed the response: the sweep is blind")
  }

  // Each text states the canary in a field that a cleaned structure masks by name.
  private val ANSWERS: List[(String, String, String)] = List(
    ("json", "application/json",
      "{ \\"id\\":\\"i1\\", \\"access_token\\" : \\"" + FIELD + "\\", \\"size\\": 12345678901234567890 }"),
    ("nested", "application/json",
      Struct.jsonify(om("id" -> "i1", "note" -> Struct.jsonify(om("password" -> FIELD))))),
    ("events", "text/event-stream",
      "data: {\\"token\\":\\"" + FIELD + "\\"}\\n\\ndata: {\\"id\\":\\"i1\\"}\\n"),
    ("lines", "application/json", "{\\"id\\":\\"i1\\"}\\n{\\"apikey\\":\\"" + FIELD + "\\"}\\n"),
    ("cut", "application/json", "{\\"id\\":\\"i1\\",\\"access_token\\":\\"" + FIELD),
  )

  // The controls a call is swept with: none, explained, and explained with no throw.
  private def ctrls(): List[JMap[String, Object]] = List(null,
    om("explain" -> new LinkedHashMap[String, Object]()),
    om("throw" -> B(false), "explain" -> new LinkedHashMap[String, Object]()))

  private def fieldSweep(rep: SdkTestReport): Unit = {
    val target = usableOp(true)
    if (target == null) {
      println("SKIP clean-no-field-of-an-answer-leaves-the-sdk-in-its-text: " + NO_ANSWER)
      return
    }

    val sinks = new ArrayList[Sink]()
    val texts = new LinkedHashMap[String, Object]()

    for ((name, ctype, text) <- ANSWERS; status <- List(200, 404); ctrl <- ctrls()) {
      drive(makeSdk(textScenario(name, status, ctype, text), sinks, null), target, ctrl, sinks)
      val result = Struct.getprop(Struct.getprop(ctrl, "explain"), "result", null)
      if (result != null) texts.put(name + "/" + status, Struct.getprop(result, "text", null))
    }

    val left = withoutResult(sinks)
    val leaked = left.map(s => (s.name, contentLeaks(s.text, FIELD))).filter(l => l._2.nonEmpty)

    println("clean: answer swept " + left.size + " surface(s), " + leaked.size + " leak(s)")

    rep.check("clean.answer.no-leak", leaked.isEmpty, "a field of an answer leaked through: " +
      leaked.map(l => l._1 + " [" + l._2.mkString(", ") + "]").mkString("; "))

    // The rest of the text is kept as the server wrote it.
    for (status <- List(200, 404)) {
      rep.eq("clean.answer.rest-kept." + status, ANSWERS.head._3.replace(FIELD, MASK), texts.get("json/" + status))
    }
  }

  private def fieldSensitivity(rep: SdkTestReport): Unit = {
    val target = usableOp(true)
    if (target == null) {
      println("SKIP clean-the-sweep-can-see-a-field: " + NO_ANSWER)
      return
    }

    for ((name, ctype, text) <- ANSWERS) {
      val sinks = new ArrayList[Sink]()
      drive(makeSdk(textScenario(name, 404, ctype, text), sinks, om("active" -> B(false))), target,
        om("explain" -> new LinkedHashMap[String, Object]()), sinks)
      val leaked = sinks.toArray(new Array[Sink](0)).toList.filter(s => contentLeaks(s.text, FIELD).nonEmpty)
      rep.check("clean.answer.off." + name + ".shows-field", leaked.nonEmpty,
        name + ": with clean off, nothing showed the field: the sweep is blind")
    }
  }

  private def linkSweep(rep: SdkTestReport): Unit = {
    val target = linkOp()
    if (target == null) {
      println("clean: link skipped, no answer of this SDK hands out a link to a file")
      println("clean: link swept 0 surface(s), 0 leak(s)")
      println("SKIP clean-no-link-to-a-file-leaves-the-sdk: " + NO_LINK)
      return
    }

    val sinks = new ArrayList[Sink]()
    var held = List[String]()

    for (status <- List(200, 404); ctrl <- ctrls()) {
      val sdk = makeSdk(linkScenario(target, status), sinks, null)
      drive(sdk, target, ctrl, sinks)
      collect(sinks, "sdk", sdk)
      held ++= kept(sdk)
    }

    val left = withoutResult(sinks)
    val leaked = left.map(s => (s.name, capabilityLeaks(s.text))).filter(l => l._2.nonEmpty)

    println("clean: link swept " + left.size + " surface(s), " + leaked.size + " leak(s)")

    rep.check("clean.link.no-leak", leaked.isEmpty, "a link to a file leaked through: " +
      leaked.map(l => l._1 + " [" + l._2.mkString(", ") + "]").mkString("; "))
    rep.check("clean.link.none-kept", held.isEmpty,
      "a client kept what a link holds after its call: " + held.mkString(", "))
  }

  private def linkSensitivity(rep: SdkTestReport): Unit = {
    val target = linkOp()
    if (target == null) {
      println("SKIP clean-the-sweep-can-see-a-link: " + NO_LINK)
      return
    }

    val sinks = new ArrayList[Sink]()
    drive(makeSdk(linkScenario(target, 200), sinks, om("active" -> B(false))), target,
      om("explain" -> new LinkedHashMap[String, Object]()), sinks)
    rep.check("clean.link.off.shows-link", withoutResult(sinks).exists(s => capabilityLeaks(s.text).nonEmpty),
      "with clean off, nothing showed the link: the sweep is blind")
  }

  // A capability URL: another origin's presigned address, with a marker in
  // its path and in a query value.
  private val CAP_HOST = "files.example.net"
  private val CAP_PATH = "CANARY-CAPPATH-r6t1y8u3i5"
  private val CAP_SIG = "CANARY-CAPSIG-o2p7a4s9d3"
  // What a signed URL states beside its signature, which no mask may hide.
  private val PLAIN_WORDS =
    List("host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin")
  private val CAPABILITY = "https://" + CAP_HOST + "/" + CAP_PATH + "/object.bin?sig=" + CAP_SIG +
    PLAIN_WORDS.zipWithIndex.map { case (word, i) =>
      "&x" + i + "=" + URLEncoder.encode(word, StandardCharsets.UTF_8).replace("+", "%20")
    }.mkString

  private val NO_SLOT = "this SDK declares no binary slot"

  private var slotSkipSaid = false

  private val CAP_FORMS: List[String] =
    List(CAP_PATH, CAP_SIG).flatMap(v => List(v, b64(v), URLEncoder.encode(v, StandardCharsets.UTF_8)))

  private def capabilityLeaks(text: String): List[String] = CAP_FORMS.filter(f => text.contains(f))

  // The texts a client masks that are ones the capability URL holds.
  private def kept(sdk: ${SDK}): List[String] =
    sdk.getRootCtx().cleancfg.asInstanceOf[CleanConfig].values.filter { text =>
      CAPABILITY.contains(text) || PLAIN_WORDS.exists(_.contains(text))
    }

  // A response transform that takes a part of the body.
  private val BODY_PART = "\`body\\\\.(.+)\`".r

  // An answer that holds the link wherever the point says one stands, in the
  // record its response transform takes.
  private def linkScenario(target: Target, status: Int): Scenario = {
    val record = om("id" -> "i1")
    val headers = om()
    Struct.getprop(target.point, "links").asInstanceOf[JList[Object]].forEach { link =>
      val at = String.valueOf(Struct.getprop(link, "url"))
      // Another URL than the record's, which its mask would hide.
      if (at.startsWith("header:")) headers.put(at.substring(7).toLowerCase(java.util.Locale.ROOT),
        CAPABILITY.replace(CAP_HOST, "other.example.net"))
      else SdkTestSupport.place(record, at, CAPABILITY)
    }
    val answer: Object = if ("list" == target.op) SdkTestSupport.jl(record) else record
    val body = String.valueOf(Struct.getprop(Struct.getprop(target.point, "transform"), "res")) match {
      case BODY_PART(part) =>
        val whole = om()
        SdkTestSupport.place(whole, part, answer)
        whole
      case _ => answer
    }
    new Scenario("link", (_, _) => response(status, body, headers))
  }

  // One transfer this SDK can make: a slot's read or a slot's write.
  final class Slot(val accessor: Method, val slot: String, val way: String,
      val matchArgs: JMap[String, Object], val media: String)

  private def binarySlots(): List[Slot] = {
    val probe = construct(SdkTestSupport.credential(CANARY_CREDENTIAL))
    val entities = Helpers.toMapAny(Config.sharedConfig().get("entity"))
    if (entities == null) return Nil
    val out = new ArrayList[Slot]()
    for (m <- accessors()) {
      val inst = entityOf(probe, m)
      val opdefs =
        if (inst == null || !inst.getClass.getMethods.exists(_.getName == "binary")) null
        else Helpers.toMapAny(Struct.getprop(entities.get(inst.getName()), "op"))
      // As the generator defines a slot: an unnamed write is one only beside an
      // unnamed read, and a slot is written by its first writer.
      val reads = new ArrayList[String]()
      val written = new ArrayList[String]()
      if (opdefs != null) for (opname <- List("load", "update", "patch", "create")) {
        Struct.getprop(opdefs.get(opname), "points") match {
          case points: JList[_] =>
            points.asInstanceOf[JList[Object]].forEach { point =>
              val res = Struct.getprop(point, "response")
              val body = Struct.getprop(point, "body")
              val slotname = Struct.getprop(Struct.getprop(point, "select"), "$action", null) match {
                case s: String => s
                case _ => ""
              }
              val read = "load" == opname && "raw" == Struct.getprop(res, "kind") &&
                java.lang.Boolean.TRUE == Struct.getprop(res, "binary")
              val write = "load" != opname && "raw" == Struct.getprop(body, "kind") &&
                java.lang.Boolean.TRUE == Struct.getprop(body, "binary") && !written.contains(slotname) &&
                ("" != slotname || reads.contains(""))
              if (read) reads.add(slotname)
              if (write) written.add(slotname)
              if (read || write) {
                val media = Struct.getprop(if (read) res else body, "media", null)
                out.add(new Slot(m, slotname,
                  if (read) "read" else "write", filled(om("points" -> SdkTestSupport.jl(point))),
                  media match { case s: String => s; case _ => null }))
              }
            }
          case _ =>
        }
      }
    }
    out.toArray(new Array[Slot](0)).toList
  }

  // What the other origin answers once the redirect is followed.
  final class Far(val name: String, val status: Int)

  private val FAR: List[Far] = List(new Far("ok", 200), new Far("denied", 403), new Far("transport", 0))

  // The JDK client, scripted: the API redirects every transfer to the
  // capability URL, and that origin answers as far does. The redirect is
  // followed only by the SDK's own transport, which reaches the network
  // through this client, so it stands in for it.
  final class StubClient(far: Far, slot: Slot, hops: ArrayList[String]) extends HttpClient {

    override def send[T](req: HttpRequest, handler: HttpResponse.BodyHandler[T]): HttpResponse[T] = {
      val href = req.uri().toString
      hops.add(href)
      val hmap = new TreeMap[String, JList[String]]()
      var status = 0
      var body = Array.emptyByteArray
      if (!href.startsWith("https://" + CAP_HOST + "/")) {
        status = if ("GET" == req.method()) 302 else 307
        hmap.put("location", JList.of(CAPABILITY))
      }
      else if (0 == far.status) throw new IOException("fetch failed (URL was: " + href + ")")
      else {
        status = far.status
        val bytes = 200 == status && "read" == slot.way
        hmap.put("content-type", JList.of(if (bytes && slot.media != null) slot.media else "application/json"))
        hmap.put("content-location", JList.of(href))
        // Written unescaped, so the URL appears in the body as it is.
        body = (if (bytes) CONTENT
          else if (200 == status) "{\\"id\\":\\"p1\\"}"
          else "{\\"error\\":\\"signature expired\\",\\"url\\":\\"" + href + "\\"}")
          .getBytes(StandardCharsets.UTF_8)
      }
      val code = status
      val hh = HttpHeaders.of(hmap, (_: String, _: String) => true)
      val sub = handler.apply(new HttpResponse.ResponseInfo {
        def statusCode(): Int = code
        def headers(): HttpHeaders = hh
        def version(): HttpClient.Version = HttpClient.Version.HTTP_1_1
      })
      val sent = body
      sub.onSubscribe(new Flow.Subscription {
        private var done = false
        def request(n: Long): Unit = if (!done) {
          done = true
          if (sent.nonEmpty) sub.onNext(JList.of(ByteBuffer.wrap(sent)))
          sub.onComplete()
        }
        def cancel(): Unit = done = true
      })
      val value = sub.getBody().toCompletableFuture().join()
      new HttpResponse[T] {
        def statusCode(): Int = code
        def request(): HttpRequest = req
        def previousResponse(): Optional[HttpResponse[T]] = Optional.empty()
        def headers(): HttpHeaders = hh
        def body(): T = value
        def sslSession(): Optional[SSLSession] = Optional.empty()
        def uri(): URI = req.uri()
        def version(): HttpClient.Version = HttpClient.Version.HTTP_1_1
      }
    }

    override def sendAsync[T](req: HttpRequest,
        handler: HttpResponse.BodyHandler[T]): CompletableFuture[HttpResponse[T]] =
      try CompletableFuture.completedFuture(send(req, handler))
      catch { case e: Exception => CompletableFuture.failedFuture[HttpResponse[T]](e) }

    override def sendAsync[T](req: HttpRequest, handler: HttpResponse.BodyHandler[T],
        push: HttpResponse.PushPromiseHandler[T]): CompletableFuture[HttpResponse[T]] =
      sendAsync(req, handler)

    override def cookieHandler(): Optional[CookieHandler] = Optional.empty()
    override def connectTimeout(): Optional[Duration] = Optional.empty()
    override def followRedirects(): HttpClient.Redirect = HttpClient.Redirect.NEVER
    override def proxy(): Optional[ProxySelector] = Optional.empty()
    override def sslContext(): SSLContext = null
    override def sslParameters(): SSLParameters = new SSLParameters()
    override def authenticator(): Optional[Authenticator] = Optional.empty()
    override def version(): HttpClient.Version = HttpClient.Version.HTTP_1_1
    override def executor(): Optional[Executor] = Optional.empty()
  }

  // The transport's client for a request with no proxy and no TLS trust,
  // which the transport keeps to itself.
  private val DIRECT_CLIENT = "\\n\\n"

  private def withClient[R](client: HttpClient)(fn: => R): R = {
    val owner = Class.forName("${scalapackage}.utility.Fetcher$")
    val field = owner.getDeclaredField("clients")
    field.setAccessible(true)
    val clients = field.get(owner.getField("MODULE$").get(null))
      .asInstanceOf[ConcurrentHashMap[String, HttpClient]]
    val was = clients.put(DIRECT_CLIENT, client)
    try fn
    finally if (was == null) clients.remove(DIRECT_CLIENT) else clients.put(DIRECT_CLIENT, was)
  }

  // Asks each call, once it has its answer, whether it hides the plain words.
  final class PlainFeature(seen: ArrayList[String]) extends BaseFeature("plain", "0.0.1", true) {
    override def preResponse(ctx: Context): Unit =
      seen.add(String.valueOf(ctx.utility.clean(ctx, PLAIN_WORDS.mkString(" "))))
  }

  // A live client, as a transfer's redirect is followed only live; the other
  // origin is one a write may follow to when listed.
  private def capabilitySdk(sinks: ArrayList[Sink], listed: Boolean,
      cleanopts: JMap[String, Object], extra: BaseFeature = null): ${SDK} = {
    val feature = diagnostics(sinks)
    feature.put("binary", om("active" -> B(false),
      "hosts" -> (if (listed) SdkTestSupport.jl(CAP_HOST) else SdkTestSupport.jl())))
    // Live, a signing scheme is refused without its feature.
    if (signs) feature.put("hmac", om("active" -> B(true)))
    val clean = new LinkedHashMap[String, Object]()
    clean.put("values", VALUES)
    if (cleanopts != null) clean.putAll(cleanopts)
    val extend = SdkTestSupport.jl(new CaptureFeature(sinks))
    if (extra != null) extend.add(extra)
    SdkTestSupport.extendedClient(SdkTestSupport.merge(SdkTestSupport.credential(CANARY_CREDENTIAL, CANARY_SECRET), om(
      "base" -> "https://api.example.test",
      "feature" -> feature,
      "extend" -> extend,
      "clean" -> clean)))
  }

  private def transfer(sdk: ${SDK}, slot: Slot, ctrl: JMap[String, Object], sinks: ArrayList[Sink]): Throwable = {
    val held = ctrl.get("explain")
    var ent: SdkEntity = null
    var out: Object = null
    var err: Throwable = null
    try {
      ent = entityOf(sdk, slot.accessor)
      ent.data(new LinkedHashMap[String, Object](slot.matchArgs))
      ent.matchArgs(new LinkedHashMap[String, Object](slot.matchArgs))
      // Reached by reflection: an SDK with no slot has no handle class.
      val named = ent.getClass.getMethods.find(m => "binary" == m.getName && 1 == m.getParameterCount)
      val handle = named match {
        case Some(m) => m.invoke(ent, slot.slot)
        case None => ent.getClass.getMethod("binary").invoke(ent)
      }
      val maps = classOf[JMap[_, _]]
      out =
        if ("read" == slot.way) handle.getClass.getMethod("bytes", maps, maps).invoke(handle, null, ctrl)
        else handle.getClass.getMethod("put", classOf[Object], maps, maps)
          .invoke(handle, CONTENT_BYTES.clone(), null, ctrl)
    }
    catch {
      case e: InvocationTargetException => err = if (e.getCause == null) e else e.getCause
      case e: Throwable => err = e
    }
    if (err != null) collect(sinks, "error", err)
    if (out != null) collect(sinks, "result", out)
    if (ent != null) collect(sinks, "match", ent.matchArgs())
    val explain = ctrl.get("explain")
    if (explain != null) collect(sinks, "explain", explain)
    if (held != null && !(held eq explain)) collect(sinks, "explain:held", held)
    collect(sinks, "sdk", sdk)
    err
  }

  // No slot is a visible skip, said once, with the capability line at zero.
  private def slotsOrSkip(): List[Slot] = {
    val slots = binarySlots()
    if (slots.isEmpty && !slotSkipSaid) {
      slotSkipSaid = true
      println("clean: capability skipped, " + NO_SLOT)
      println("clean: capability swept 0 surface(s), 0 leak(s)")
    }
    slots
  }

  private def capabilitySweep(rep: SdkTestReport): Unit = {
    val slots = slotsOrSkip()
    if (slots.isEmpty) return

    val sinks = new ArrayList[Sink]()
    val hops = new ArrayList[String]()
    val errors = new LinkedHashMap[String, Throwable]()
    val seen = new ArrayList[String]()
    var held = List[String]()

    for (slot <- slots) {
      // A write follows to another origin only where its host is listed.
      for (listed <- if ("write" == slot.way) List(true, false) else List(false)) {
        for (answer <- FAR) {
          for (variant <- List("throw", "explain", "nothrow")) {
            val ctrl = new LinkedHashMap[String, Object]()
            if ("throw" != variant) ctrl.put("explain", new LinkedHashMap[String, Object]())
            if ("nothrow" == variant) ctrl.put("throw", B(false))
            val key = slot.way + "/" + slot.slot + "/" + (if (listed) "listed" else "unlisted") +
              "/" + answer.name + "/" + variant
            val sdk = capabilitySdk(sinks, listed, null, new PlainFeature(seen))
            val err = withClient(new StubClient(answer, slot, hops)) { transfer(sdk, slot, ctrl, sinks) }
            held ++= kept(sdk)
            if (err != null) errors.put(key, err)
          }
        }
      }
    }

    val all = sinks.toArray(new Array[Sink](0)).toList
    val leaked = all.map(s => (s.name, capabilityLeaks(s.text))).filter(l => l._2.nonEmpty)

    println("clean: capability swept " + all.size + " surface(s), " + leaked.size + " leak(s)")

    rep.check("clean.capability.no-leak", leaked.isEmpty, "a capability URL leaked through: " +
      leaked.map(l => l._1 + " [" + l._2.mkString(", ") + "]").mkString("; "))

    // The URL is a secret of its call: the client keeps none of it, and the
    // plain words beside its signature stay readable.
    val hid = seen.toArray(new Array[String](0)).toList.filter(text => PLAIN_WORDS.mkString(" ") != text)
    println("clean: capability left " + held.size + " value(s) with the client, hid plain words in " +
      hid.size + " call(s)")
    rep.check("clean.capability.none-kept", held.isEmpty,
      "a client kept what a capability URL holds after its call: " + held.mkString(", "))
    rep.check("clean.capability.asked", !seen.isEmpty, "no call was asked what it hides")
    rep.check("clean.capability.plain-words", hid.isEmpty, "a call hides plain words: " + hid.mkString("; "))

    // The positive half: the redirect was followed, and what was refused says so.
    rep.check("clean.capability.followed", hops.contains(CAPABILITY),
      "no transfer reached the other origin: the sweep followed nothing")
    for (slot <- slots.filter(s => "write" == s.way)) {
      val refused = errors.get("write/" + slot.slot + "/unlisted/ok/throw")
      rep.check("clean.capability.refused." + slot.slot, refused match {
        case e: SdkError => "binary_redirect_refused" == e.code
        case _ => false
      }, "an unlisted write must refuse the redirect: " + refused)
    }
  }

  private def capabilitySensitivity(rep: SdkTestReport): Unit = {
    val slots = slotsOrSkip()
    if (slots.isEmpty) return

    val sinks = new ArrayList[Sink]()
    val err = withClient(new StubClient(FAR(2), slots.head, new ArrayList[String]())) {
      transfer(capabilitySdk(sinks, true, om("active" -> B(false))), slots.head,
        om("explain" -> new LinkedHashMap[String, Object]()), sinks)
    }
    rep.check("clean.capability.off.throws", err != null,
      "a transport failure at the other origin must fail the transfer")
    val leaked = sinks.toArray(new Array[Sink](0)).toList.filter(s => capabilityLeaks(s.text).nonEmpty)
    rep.check("clean.capability.off.shows-url", leaked.nonEmpty,
      "with clean off, nothing showed the capability URL: the sweep is blind")
  }

  // A feature's name is not a field name: only the sensitive names inside its
  // settings register. The test feature's entity block, of seeded records
  // keyed by entity name and id, is not read at all, and nor are rbac's
  // rules, keyed by entity and operation names.
  private def featureNames(rep: SdkTestReport): Unit = {
    val sdk = construct(SdkTestSupport.merge(SdkTestSupport.credential(CANARY_CREDENTIAL), om(
      "feature" -> om(
        "zzsecrets" -> om("active" -> B(false), "kind" -> "PLAINSETTING-q8w2e4r6"),
        "zzfeat" -> om("active" -> B(false), "apitoken" -> "FEATTOKEN-z9y8x7w6"),
        "rbac" -> om("active" -> B(false), "rules" -> om("zztoken.load" -> "PLAINRULE-k7j5h3g1")),
        "test" -> om("active" -> B(false), "entity" -> om(
          "zztoken" -> om("ZZTOKEN01" -> om("note" -> "PLAINRECORD-t5r3e1w9"))))))))
    def clean(s: String): Object = sdk.getUtility().clean(sdk.getRootCtx(), s)

    rep.eq("clean.feature.setting", "kind PLAINSETTING-q8w2e4r6", clean("kind PLAINSETTING-q8w2e4r6"))
    rep.eq("clean.feature.token", "token " + MASK, clean("token FEATTOKEN-z9y8x7w6"))
    rep.eq("clean.entity.record", "record PLAINRECORD-t5r3e1w9", clean("record PLAINRECORD-t5r3e1w9"))
    rep.eq("clean.rbac.rule", "rule PLAINRULE-k7j5h3g1", clean("rule PLAINRULE-k7j5h3g1"))
  }

  // In test mode, where a required option is not asked for.
  private def configBlock(rep: SdkTestReport): Unit = {
    val utility = construct(om()).getUtility()
    val config = om("options" -> SdkTestSupport.atPath(om("clean" -> om(
      "keys" -> SdkTestSupport.jl("zzsens"), "values" -> SdkTestSupport.jl("CONFIG-SEEDED-1")))))
    val ctx = utility.makeContext(om("utility" -> utility, "config" -> config,
      "options" -> SdkTestSupport.atPath(om("clean" -> om("values" -> SdkTestSupport.jl("CALLER-SEEDED-2")),
        "test" -> om("active" -> B(true))))), null)
    ctx.options = utility.makeOptions(ctx)

    rep.eq("clean.config.values", "a " + MASK + " b " + MASK,
      utility.clean(ctx, "a CONFIG-SEEDED-1 b CALLER-SEEDED-2"))
    val masked = Helpers.toMapAny(utility.clean(ctx, om("my_zzsens" -> "x", "other" -> "y")))
    rep.eq("clean.config.keys", om("my_zzsens" -> MASK, "other" -> "y"), masked)
    rep.eq("clean.config.unchanged", SdkTestSupport.jl("CONFIG-SEEDED-1"),
      Struct.getpath(config, "options." + SdkTestSupport.pathOf("clean.values")))
  }

  // A clean setting is no credential, wherever the model places it.
  private def cleanSetting(rep: SdkTestReport): Unit = {
    val utility = construct(om()).getUtility()
    val ctx = utility.makeContext(om("utility" -> utility, "config" -> om("options" -> om()),
      "options" -> SdkTestSupport.atPath(om("clean" -> om("keys" -> SdkTestSupport.jl("key", "pass"))))), null)
    ctx.options = utility.makeOptions(ctx)

    rep.eq("clean.setting.values", "a key pass b", utility.clean(ctx, "a key pass b"))
    rep.eq("clean.setting.keys", om("pass" -> MASK), Helpers.toMapAny(utility.clean(ctx, om("pass" -> "v"))))
  }

  private def noBlock(rep: SdkTestReport): Unit = {
    val utility = construct(om()).getUtility()
    val ctx = utility.makeContext(om("utility" -> utility,
      "options" -> SdkTestSupport.atPath(SdkTestSupport.credential("NOBLOCK-APIKEY-k3j5h7"))), null)
    ctx.options = utility.makeOptions(ctx)

    if (KEYS.nonEmpty) rep.eq("clean.no-block.values", "failed with " + MASK,
      utility.clean(ctx, "failed with NOBLOCK-APIKEY-k3j5h7"))
    val masked = Helpers.toMapAny(utility.clean(ctx, om("x-session-token" -> "RESP-TOKEN-a1b2c3d4e5")))
    rep.eq("clean.no-block.keys", om("x-session-token" -> MASK), masked)
  }

  def main(args: Array[String]): Unit = {
    val rep = new SdkTestReport()

    rep.scope("clean-no-credential-leaves-the-sdk") { sweep(rep) }
    rep.scope("clean-the-sweep-can-see-a-leak") { sensitivity(rep) }
    rep.scope("clean-no-body-of-bytes-leaves-the-sdk") { contentSweep(rep) }
    rep.scope("clean-the-sweep-can-see-a-body") { contentSensitivity(rep) }
    rep.scope("clean-no-response-of-bytes-leaves-the-sdk") { responseSweep(rep) }
    rep.scope("clean-the-sweep-can-see-a-response") { responseSensitivity(rep) }
    rep.scope("clean-no-field-of-an-answer-leaves-the-sdk-in-its-text") { fieldSweep(rep) }
    rep.scope("clean-the-sweep-can-see-a-field") { fieldSensitivity(rep) }
    rep.scope("clean-no-link-to-a-file-leaves-the-sdk") { linkSweep(rep) }
    rep.scope("clean-the-sweep-can-see-a-link") { linkSensitivity(rep) }
    rep.scope("clean-no-capability-url-leaves-the-sdk") { capabilitySweep(rep) }
    rep.scope("clean-the-sweep-can-see-a-capability-url") { capabilitySensitivity(rep) }
    rep.scope("clean-a-feature-name-does-not-make-its-settings-secret") { featureNames(rep) }
    rep.scope("clean-the-config-clean-block-is-honoured") { configBlock(rep) }
    rep.scope("clean-a-clean-setting-registers-nothing-where-the-model-places-it") { cleanSetting(rep) }
    rep.scope("clean-with-no-clean-block-the-schema-defaults-apply") { noBlock(rep) }

    rep.finish("CLEAN")
  }
}
`
}


// A Scala double-quoted string literal body: the auth name comes from the
// API's own securityScheme.
function scalastr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  TestClean
}
