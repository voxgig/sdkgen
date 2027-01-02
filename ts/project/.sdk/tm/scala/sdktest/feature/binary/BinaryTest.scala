// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config, so no case names an entity.
//
// A caller reaches a slot through the entity's own class:
//   client.episode(null).asInstanceOf[EpisodeEntity].binary("audio").save("take.wav")
// The suite is the same for every API, so it finds `binary` on the entity's
// class and calls the handle reflectively, with every argument given.
// Run: scala-cli run . --main-class SdkBinaryTestMain

import java.io.{ByteArrayInputStream, ByteArrayOutputStream, InputStream, OutputStream}
import java.lang.reflect.InvocationTargetException
import java.net.{InetAddress, InetSocketAddress, ServerSocket, Socket, URI, URLDecoder, URLEncoder}
import java.net.http.{HttpClient, HttpRequest, HttpResponse}
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.charset.StandardCharsets
import java.nio.file.{Files, Path}
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest
import java.util.{ArrayList, Base64, LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.{CountDownLatch, Executors, FutureTask, TimeUnit}
import java.util.function.{BiFunction, Supplier}
import java.util.zip.GZIPOutputStream

import com.sun.net.httpserver.{HttpExchange, HttpServer}

import SCALAPACKAGE.core.{BinarySourceBase, Config, Context, Helpers, ProjectNameSDK, Response, SdkEntity, SdkError}
import SCALAPACKAGE.feature.{BinaryPlugin, TestFeature}
import SCALAPACKAGE.utility.ResultBody

object SdkBinaryTestMain {

  private val Latin1 = StandardCharsets.ISO_8859_1
  private val ETAG = "\"v1\""
  private val CAPABILITY = "CAP-k3y-q8w2"
  private val SIZE = 70000

  final case class Arrived(method: String, url: String, headers: Map[String, String], body: Array[Byte])

  final case class Slot(entity: String, slot: String, op: String, point: JMap[String, Object])

  final case class BinaryCase(name: String, run: Net => Unit)

  // The plugins this SDK was generated with, as the feature reads them.
  private lazy val PLUGINS: Seq[String] =
    Config.featurePlugins("binary").collect { case p: BinaryPlugin => p.name }.sorted

  def has(plugin: String): Boolean = PLUGINS.contains(plugin)

  // A feature this SDK was generated with: on when asked for. Only the
  // refusal of an unknown feature means "not generated"; any other failure
  // to build the probe is the suite's own.
  private def featured(feature: String): Boolean =
    try {
      val sdk = new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> "http://api.test", "auth" -> om("active" -> B(false)),
        "feature" -> om(feature -> om("active" -> B(true))))))
      sdk.features.toArray.exists {
        case f: SCALAPACKAGE.core.Feature => feature == f.getName()
        case _ => false
      }
    }
    catch { case e: SdkError if e.code == "feature_unknown" => false }

  // A loopback origin that serves a generated file per URL and keeps each request.
  final class Net {
    private val server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0)
    private val pool = Executors.newCachedThreadPool()
    private val released = new CountDownLatch(1)
    val arrivals = new ArrayList[Arrived]()
    @volatile var fault: String = null
    @volatile var name: String = "take.bin"
    var points: Seq[Slot] = Nil

    val base: String = "http://127.0.0.1:" + server.getAddress.getPort

    def file(url: String): Array[Byte] = Array.tabulate[Byte](SIZE)(i => ((i * 7 + url.length) & 255).toByte)

    def reset(): Unit = {
      arrivals.synchronized(arrivals.clear())
      farArrivals.synchronized(farArrivals.clear())
      fault = null
      name = "take.bin"
    }

    def arrived(): Int = arrivals.synchronized(arrivals.size())

    def at(i: Int): Arrived = arrivals.synchronized(arrivals.get(i))

    // The other origin, on localhost: it answers FAR-BYTES in the media asked for.
    val farArrivals = new ArrayList[Arrived]()
    @volatile var farMedia: String = "application/octet-stream"
    private val far = HttpServer.create(new InetSocketAddress("localhost", 0), 0)
    val farBase: String = "http://localhost:" + far.getAddress.getPort
    far.setExecutor(pool)
    far.createContext("/", (ex: HttpExchange) => {
      try {
        val headers = scala.collection.mutable.Map[String, String]()
        ex.getRequestHeaders.forEach((k, v) => headers.put(k.toLowerCase(java.util.Locale.ROOT), String.join(", ", v)))
        val sent = ex.getRequestBody.readAllBytes()
        farArrivals.synchronized(farArrivals.add(Arrived(ex.getRequestMethod, ex.getRequestURI.toString, headers.toMap, sent)))
        val body = "FAR-BYTES".getBytes(StandardCharsets.UTF_8)
        ex.getResponseHeaders.set("Content-Type", farMedia)
        ex.sendResponseHeaders(200, body.length.toLong)
        ex.getResponseBody.write(body)
      }
      catch { case _: java.io.IOException => }
      finally ex.close()
    })
    far.start()

    private def media(url: String): String =
      points.find(s => urlOf(s.point) == url).map(s => Helpers.toMapAny(s.point.get("response"))) match {
        case Some(rs) if rs != null && rs.get("media").isInstanceOf[String] => rs.get("media").asInstanceOf[String]
        case _ => "application/octet-stream"
      }

    server.setExecutor(pool)
    server.createContext("/", (ex: HttpExchange) => {
      try serve(ex)
      catch { case _: java.io.IOException => }
      finally ex.close()
    })
    server.start()

    private def serve(ex: HttpExchange): Unit = {
      val headers = scala.collection.mutable.Map[String, String]()
      ex.getRequestHeaders.forEach((k, v) => headers.put(k.toLowerCase(java.util.Locale.ROOT), String.join(", ", v)))
      val sent = ex.getRequestBody.readAllBytes()
      val url = ex.getRequestURI.getPath
      arrivals.synchronized(arrivals.add(Arrived(ex.getRequestMethod, url, headers.toMap, sent)))
      val out = ex.getResponseHeaders

      if ("far" == fault) {
        out.set("Location", if ("GET" == ex.getRequestMethod) farBase + "/far?sig=" + CAPABILITY else farBase + "/up")
        ex.sendResponseHeaders(if ("GET" == ex.getRequestMethod) 302 else 307, -1)
        return
      }

      if ("GET" != ex.getRequestMethod) {
        val reply = if ((headers.contains("if-match") && ETAG != headers("if-match")) ||
            headers.get("if-none-match").contains("*")) {
          out.set("Content-Type", "application/json")
          (412, "{\"error\":\"precondition\"}")
        }
        else {
          out.set("Content-Type", "application/json")
          out.set("ETag", "\"v2\"")
          (200, "{\"id\":\"p1\"}")
        }
        val body = reply._2.getBytes(StandardCharsets.UTF_8)
        ex.sendResponseHeaders(reply._1, body.length.toLong)
        ex.getResponseBody.write(body)
        return
      }

      val body = file(url)
      out.set("Content-Type", if ("wrongtype" == fault) "text/html" else media(url))
      out.set("ETag", ETAG)
      out.set("Accept-Ranges", "bytes")
      out.set("Content-Disposition", if (name.forall(c => 0x20 <= c && c <= 0x7e))
        "attachment; filename=\"" + name.replace("\\", "\\\\").replace("\"", "\\\"") + "\""
      else "attachment; filename*=UTF-8''" + URLEncoder.encode(name, StandardCharsets.UTF_8).replace("+", "%20"))
      if ("nodigest" != fault && "sha512" != fault) {
        out.set("Repr-Digest", sha("sha-256", if ("corrupt" == fault) "x".getBytes else body))
      }
      if ("sha512" == fault) out.set("Content-Digest", sha("sha-512", body))

      val range = "^bytes=(\\d*)-(\\d*)$".r.findFirstMatchIn(headers.getOrElse("range", ""))
      if (range.isDefined && "norange" != fault) {
        val m = range.get
        var start = if (m.group(1).isEmpty) SIZE - m.group(2).toInt else m.group(1).toInt
        var end = if (m.group(1).isEmpty) SIZE - 1 else Math.min(m.group(2).toInt, SIZE - 1)
        if ("badrange" == fault) { start += 1; end += 1 }
        val part = java.util.Arrays.copyOfRange(body, start, end + 1)
        out.set("Content-Range", "bytes " + start + "-" + end + "/" + SIZE)
        ex.sendResponseHeaders(206, part.length.toLong)
        ex.getResponseBody.write(part)
        return
      }

      if ("gzip" == fault) {
        val zipped = packed(body)
        out.set("Content-Encoding", "gzip")
        ex.sendResponseHeaders(200, zipped.length.toLong)
        ex.getResponseBody.write(zipped)
        return
      }

      if ("chunked" == fault) {
        ex.sendResponseHeaders(200, 0)
        ex.getResponseBody.write(body, 0, 1000)
        ex.getResponseBody.flush()
        ex.getResponseBody.write(body, 1000, SIZE - 1000)
        return
      }

      ex.sendResponseHeaders(200, SIZE.toLong)
      if ("stall" == fault) {
        ex.getResponseBody.write(body, 0, 1000)
        ex.getResponseBody.flush()
        released.await(10, TimeUnit.SECONDS)
        return
      }
      ex.getResponseBody.write(body)
    }

    def stop(): Unit = {
      released.countDown()
      server.stop(0)
      far.stop(0)
      pool.shutdownNow()
    }
  }

  private def check(cond: Boolean, msg: => String): Unit = if (!cond) throw new AssertionError(msg)

  private def same(label: String, exp: Object, act: Object): Unit = {
    val equal = (exp, act) match {
      case (a: java.lang.Number, b: java.lang.Number) => a.doubleValue == b.doubleValue
      case (a: Array[Byte], b: Array[Byte]) => java.util.Arrays.equals(a, b)
      case _ => java.util.Objects.equals(exp, act)
    }
    check(equal, label + ": expected " + show(exp) + ", got " + show(act))
  }

  private def show(v: Object): String = v match {
    case b: Array[Byte] => "<" + b.length + " bytes>"
    case other => String.valueOf(other)
  }

  private def om(kv: (String, Object)*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    kv.foreach { case (k, v) => m.put(k, v) }
    m
  }

  private def I(n: Int): Object = java.lang.Integer.valueOf(n)

  private def B(b: Boolean): Object = java.lang.Boolean.valueOf(b)

  def sha(alg: String, body: Array[Byte]): String =
    alg + "=:" + Base64.getEncoder.encodeToString(
      MessageDigest.getInstance(alg.toUpperCase(java.util.Locale.ROOT)).digest(body)) + ":"

  private def packed(data: Array[Byte]): Array[Byte] = {
    val out = new ByteArrayOutputStream()
    val gzip = new GZIPOutputStream(out)
    gzip.write(data)
    gzip.close()
    out.toByteArray
  }

  private def unwrapped(err: Throwable): Throwable = err match {
    case e: InvocationTargetException if e.getCause != null => unwrapped(e.getCause)
    case e => e
  }

  // A supplied fetch that answers when the transfer timer interrupts it, or
  // 150 ms on, deaf to the interrupt.
  private def hold(woken: Boolean): Unit = {
    val end = System.nanoTime() + (if (woken) 5000L else 150L) * 1000000L
    var waiting = true
    while (waiting && System.nanoTime() < end) {
      try Thread.sleep(Math.max(1L, (end - System.nanoTime()) / 1000000L))
      catch { case _: InterruptedException => if (woken) waiting = false }
    }
  }

  private def settle(until: => Boolean): Unit = {
    var i = 0
    while (i < 200 && !until) { Thread.sleep(5); i += 1 }
  }

  def refused(what: => Any): SdkError =
    try { what; throw new AssertionError("expected a refusal") }
    catch {
      case e: AssertionError => throw e
      case e: Throwable => unwrapped(e) match {
        case se: SdkError => se
        case other => throw new AssertionError("expected an SDK error, got " + other, other)
      }
    }

  private def code(what: => Any): String = refused(what).code

  def tmpdir(): Path = { val d = Files.createTempDirectory("binary-test-"); made.add(d); d }

  def listing(dir: Path): Seq[String] = {
    val s = Files.list(dir)
    try s.toArray.toSeq.map(p => p.asInstanceOf[Path].getFileName.toString).sorted
    finally s.close()
  }

  private def listOf(v: Object): Seq[Object] = v match {
    case l: JList[_] => l.toArray.toSeq
    case _ => Seq.empty
  }

  private def urlOf(point: JMap[String, Object]): String =
    "/" + listOf(point.get("parts")).map {
      case s: String if s.startsWith("{") => "p1"
      case s => String.valueOf(s)
    }.mkString("/")

  // The match and data a call on the point needs: its path parameters and the
  // fields its selector requires.
  def params(point: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    listOf(point.get("parts")).foreach {
      case s: String if s.startsWith("{") && s.endsWith("}") => out.put(s.substring(1, s.length - 1), "p1")
      case _ =>
    }
    listOf(prop(point.get("select"), "exist")).foreach(key => out.putIfAbsent(String.valueOf(key), "p1"))
    out
  }

  private def select(slot: String): JMap[String, Object] = if ("" == slot) om() else om("$action" -> slot)

  private def merge(maps: JMap[String, Object]*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    maps.foreach(m.putAll)
    m
  }

  // The entity accessor of the client, by entity name.
  def entity(client: ProjectNameSDK, ename: String): SdkEntity =
    classOf[ProjectNameSDK].getMethods.toSeq
      .filter(m => classOf[SdkEntity].isAssignableFrom(m.getReturnType) && 1 == m.getParameterCount)
      .map(m => m.invoke(client, Seq[Object](null)*).asInstanceOf[SdkEntity])
      .find(e => e != null && e.getName() == ename)
      .getOrElse(throw new IllegalStateException("no accessor for " + ename))

  def rawBinary(part: Object): Boolean =
    "raw" == prop(part, "kind") && java.lang.Boolean.TRUE == prop(part, "binary")

  def slotName(point: JMap[String, Object]): String = prop(point.get("select"), "$action") match {
    case s: String => s
    case _ => ""
  }

  // The slots as the generator defines them: a raw binary load reads one, a
  // raw binary update, patch or create writes one, and an unnamed write is a
  // slot only beside an unnamed read. Beside them, multipart bodies with a file.
  private def slots(): (Seq[Slot], Seq[Slot], Seq[Slot]) = {
    val read = scala.collection.mutable.ArrayBuffer[Slot]()
    val write = scala.collection.mutable.ArrayBuffer[Slot]()
    val multipart = scala.collection.mutable.ArrayBuffer[Slot]()
    val entities = Helpers.toMapAny(Config.sharedConfig().get("entity"))
    if (entities == null) return (Nil, Nil, Nil)
    for (ename <- entities.keySet().toArray(Array.empty[String]).sorted) {
      val ops = Helpers.toMapAny(Helpers.toMapAny(entities.get(ename)).get("op"))
      def points(opname: String): Seq[JMap[String, Object]] =
        if (ops == null) Nil else listOf(prop(ops, opname) match { case null => null; case o => prop(o, "points") })
          .map(Helpers.toMapAny).filter(_ != null)
      for (point <- points("load") if rawBinary(point.get("response"))) {
        read += Slot(ename, slotName(point), "load", point)
      }
      for (opname <- Seq("update", "patch", "create"); point <- points(opname)) {
        val slot = slotName(point)
        if (rawBinary(point.get("body")) && !write.exists(w => w.entity == ename && w.slot == slot) &&
            ("" != slot || read.exists(r => r.entity == ename && "" == r.slot))) {
          write += Slot(ename, slot, opname, point)
        }
      }
      for (opname <- Seq("create", "patch", "update"); point <- points(opname)) {
        val rb = Helpers.toMapAny(point.get("body"))
        if (rb != null && "multipart" == rb.get("kind") &&
            listOf(rb.get("fields")).exists(f => java.lang.Boolean.TRUE == prop(f, "binary"))) {
          multipart += Slot(ename, slotName(point), opname, point)
        }
      }
    }
    (read.toSeq.filter(reached), write.toSeq.filter(reached), multipart.toSeq.filter(reached))
  }

  private def prop(v: Object, key: String): Object = Helpers.toMapAny(v) match {
    case null => null
    case m => m.get(key)
  }

  // The listener finds a file by its route, to which a project may add a prefix.
  def client(base: String, opts: JMap[String, Object] = om(), sdkopts: JMap[String, Object] = om(),
      features: JMap[String, Object] = om()): ProjectNameSDK = {
    val feature = merge(features, om("binary" -> merge(om("active" -> B(true)), opts)))
    val named = Helpers.toMapAny(sdkopts.get("feature"))
    if (named != null) feature.putAll(named)
    new ProjectNameSDK(SdkTestSupport.atPath(
      merge(om("base" -> base, "auth" -> om("active" -> B(false)), "path" -> om("prefix" -> "", "suffix" -> "")),
        sdkopts, om("feature" -> feature))))
  }

  // The runs at once, each on a thread of its own; the first failure is the case's.
  private def together(runs: (() => Unit)*): Unit = {
    val pool = Executors.newFixedThreadPool(runs.size)
    try {
      val all = runs.map(run => pool.submit(new java.util.concurrent.Callable[Unit] { def call(): Unit = run() }))
      for (one <- all) {
        try one.get()
        catch { case err: java.util.concurrent.ExecutionException => throw (if (err.getCause != null) err.getCause else err) }
      }
    }
    finally pool.shutdownNow()
  }

  // An entity of the slot addressed at its path parameters, or holding `matched` alone, and its handle.
  private def handle(sdk: ProjectNameSDK, slot: Slot, matched: JMap[String, Object] = null): (SdkEntity, Object) = {
    val ent = entity(sdk, slot.entity)
    if (matched == null) ent.data(held(slot))
    ent.matchArgs(if (matched == null) held(slot) else matched)
    (ent, binaryOf(ent, slot.slot))
  }

  def binaryOf(ent: SdkEntity, slot: String): Object = {
    val binary = ent.getClass.getMethods.find(_.getName == "binary")
      .getOrElse(throw new IllegalStateException(ent.getName() + " has no binary()"))
    binary.invoke(ent, (if (0 == binary.getParameterCount) Seq[Object]() else Seq[Object](slot))*)
  }

  // Whether this SDK was generated with a body codec.
  def codec(name: String): Boolean = client("http://api.test").getUtility().codec.containsKey(name)

  def call(target: Object, method: String, args: Object*): Object = {
    val m = target.getClass.getMethods.find(m => m.getName == method && m.getParameterCount == args.length)
      .getOrElse(throw new IllegalStateException("no method " + method + "/" + args.length))
    try m.invoke(target, args*)
    catch { case e: InvocationTargetException => throw unwrapped(e) }
  }

  private def bytes(h: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): Array[Byte] =
    call(h, "bytes", opts, ctrl).asInstanceOf[Array[Byte]]

  private def info(h: Object): JMap[String, Object] = Helpers.toMapAny(call(h, "info"))

  private def readAll(in: InputStream): Array[Byte] = try in.readAllBytes() finally in.close()

  // A transport that answers with the listener's headers and one byte fewer
  // than they declare, as a reader: the response `stream` of the transport contract.
  private def shortFetch(): BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) => {
    val req = HttpRequest.newBuilder(URI.create(url)).GET()
    Helpers.toMapAny(fetchdef.get("headers")) match {
      case null =>
      case hm => hm.forEach((k, v) => if (!Seq("content-length", "host", "connection").contains(k.toLowerCase(java.util.Locale.ROOT)))
        req.setHeader(k, String.valueOf(v)))
    }
    val res = HttpClient.newHttpClient().send(req.build(), HttpResponse.BodyHandlers.ofByteArray())
    val headers = new LinkedHashMap[String, Object]()
    res.headers().map().forEach((k, v) => headers.put(k.toLowerCase(java.util.Locale.ROOT), String.join(", ", v)))
    val all = res.body()
    val json: Supplier[Object] = () => null
    om("status" -> I(res.statusCode()), "statusText" -> "", "headers" -> headers, "json" -> json,
      "stream" -> new ByteArrayInputStream(all, 0, all.length - 1))
  }

  private def readCases(slot: Slot): Seq[BinaryCase] = {
    val label = slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val url = urlOf(slot.point)
    val out = scala.collection.mutable.ArrayBuffer[BinaryCase]()
    def add(name: String)(run: Net => Unit): Unit = out += BinaryCase(label + ": " + name, run)

    add("bytes() reads the whole file, verified") { net =>
      val (_, h) = handle(client(net.base), slot)
      same("bytes", net.file(url), bytes(h))
      val i = info(h)
      same("size", I(SIZE), i.get("size"))
      same("etag", ETAG, i.get("etag"))
      same("name", "take.bin", i.get("name"))
      same("verified", B(has("digest")), prop(i.get("digest"), "verified"))
      same("accept-encoding", "identity", net.at(0).headers.getOrElse("accept-encoding", null))
    }

    add("bytes() reads a range { start, length }") { net =>
      val (_, h) = handle(client(net.base), slot)
      same("bytes", java.util.Arrays.copyOfRange(net.file(url), 10, 15),
        bytes(h, om("range" -> om("start" -> I(10), "length" -> I(5)))))
      same("range", "bytes=10-14", net.at(0).headers.getOrElse("range", null))
      val r = Helpers.toMapAny(info(h).get("range"))
      same("start", I(10), r.get("start"))
      same("end", I(14), r.get("end"))
      same("total", I(SIZE), r.get("total"))
    }

    add("bytes() reads a range { last }") { net =>
      val (_, h) = handle(client(net.base), slot)
      same("bytes", java.util.Arrays.copyOfRange(net.file(url), SIZE - 4, SIZE),
        bytes(h, om("range" -> om("last" -> I(4)))))
    }

    add("a range the server ignores is refused, unless taken whole") { net =>
      net.fault = "norange"
      val (_, h) = handle(client(net.base), slot)
      same("code", "binary_range_ignored", code(bytes(h, om("range" -> om("start" -> I(0), "length" -> I(4))))))
      same("size", I(SIZE), I(bytes(h, om("range" -> om("start" -> I(0), "length" -> I(4)),
        "acceptWhole" -> B(true))).length))
    }

    add("a 206 for another range is refused") { net =>
      net.fault = "badrange"
      val (_, h) = handle(client(net.base), slot)
      same("code", "binary_truncated", code(bytes(h, om("range" -> om("start" -> I(0), "length" -> I(4))))))
    }

    add("an invalid range is refused before any request") { net =>
      val (_, h) = handle(client(net.base), slot)
      same("code", "binary_range_invalid", code(bytes(h, om("range" -> om("start" -> I(-1), "length" -> I(4))))))
      same("arrived", I(0), I(net.arrived()))
    }

    add("an undeclared media type is refused") { net =>
      net.fault = "wrongtype"
      val (_, h) = handle(client(net.base), slot)
      same("code", "binary_type_unexpected", code(bytes(h)))
    }

    add("a compressed answer is refused") { net =>
      net.fault = "gzip"
      val (_, h) = handle(client(net.base), slot)
      same("code", "binary_type_unexpected", code(bytes(h)))
    }

    add("fewer bytes than declared is a failed transfer") { net =>
      val (_, h) = handle(client(net.base, om(), om("system" -> om("fetch" -> shortFetch()))), slot)
      same("code", "binary_truncated", code(bytes(h)))
    }

    add("past limit.buffer is refused in memory") { net =>
      val (_, h) = handle(client(net.base, om(), om("limit" -> om("buffer" -> I(100)))), slot)
      same("code", "binary_too_large", code(bytes(h)))
    }

    add("past limit.buffer with no declared length is refused as it arrives") { net =>
      net.fault = "chunked"
      val (_, h) = handle(client(net.base, om(), om("limit" -> om("buffer" -> I(100)))), slot)
      same("code", "binary_too_large", code(bytes(h)))
    }

    add("a digest that does not match fails closed") { net =>
      net.fault = "corrupt"
      val (_, h) = handle(client(net.base), slot)
      if (has("digest")) same("code", "binary_digest_mismatch", code(bytes(h)))
      else {
        bytes(h)
        same("verified", B(false), prop(info(h).get("digest"), "verified"))
      }
    }

    add("a SHA-512 Content-Digest is verified") { net =>
      net.fault = "sha512"
      val (_, h) = handle(client(net.base), slot)
      bytes(h)
      same("algorithm", "sha-512", prop(info(h).get("digest"), "algorithm"))
      same("verified", B(has("digest")), prop(info(h).get("digest"), "verified"))
    }

    add("digest.required refuses a file with no digest") { net =>
      net.fault = "nodigest"
      val (_, h) = handle(client(net.base, om("digest" -> om("required" -> B(true)))), slot)
      same("code", "binary_digest_required", code(bytes(h)))
    }

    add("read: false refuses before any request") { net =>
      val (_, h) = handle(client(net.base, om("read" -> B(false))), slot)
      same("code", "binary_denied", code(bytes(h)))
      if (has("fs")) {
        val dir = tmpdir()
        Files.write(dir.resolve("kept.bin"), "mine".getBytes)
        same("save", "binary_denied", code(call(h, "save", dir.resolve("kept.bin").toString, null, null)))
      }
      same("arrived", I(0), I(net.arrived()))
    }

    add("progress reports the count, and once at the end") { net =>
      val seen = new ArrayList[JMap[String, Object]]()
      val (_, h) = handle(client(net.base), slot)
      bytes(h, null, om("progress" -> ((p: JMap[String, Object]) => { seen.add(p); () })))
      check(0 < seen.size(), "no progress")
      val last = seen.get(seen.size() - 1)
      same("slot", slot.slot, last.get("slot"))
      same("direction", "read", last.get("direction"))
      same("count", I(SIZE), last.get("count"))
      same("total", I(SIZE), last.get("total"))
      same("attempt", I(1), last.get("attempt"))
      same("restarted", B(false), last.get("restarted"))
    }

    add("origins through the handle: a download follows, an upload does not") { net =>
      net.fault = "far"
      net.farMedia = Helpers.toMapAny(slot.point.get("response")).get("media").asInstanceOf[String]
      val opts = SdkTestSupport.credential("CRED-z7x1", "CRED-z7x1")
      opts.putAll(om("base" -> net.base, "clean" -> om("values" -> java.util.List.of("CRED-z7x1")),
        "headers" -> om("authorization" -> "Bearer CRED-z7x1"),
        "feature" -> om("binary" -> om("active" -> B(true)))))
      val sdk = new ProjectNameSDK(SdkTestSupport.atPath(SdkTestSupport.signed(opts)))
      val (ent, h) = handle(sdk, slot)
      same("bytes", "FAR-BYTES", new String(bytes(h), StandardCharsets.UTF_8))
      check(net.at(0).headers.contains("authorization"), "the API did not get the credential")
      check(!net.farArrivals.toArray.exists(_.asInstanceOf[Arrived].headers.contains("authorization")),
        "the other origin got the credential")
      writer(slot) match {
        case Some(w) =>
          net.farArrivals.synchronized(net.farArrivals.clear())
          val explain = om()
          val wh = handle(sdk, w)._2
          same("put", "binary_redirect_refused", code(call(wh, "put", sdk.binary.bytes("up".getBytes), null,
            om("explain" -> explain))))
          same("far", I(0), I(net.farArrivals.size()))
          check(!explain.isEmpty, "the explain record is empty")
          check(!String.valueOf(explain).contains(CAPABILITY), String.valueOf(explain))
        case None =>
      }
    }

    if (has("stream")) {
      add("stream() yields the file a chunk at a time") { net =>
        val (_, h) = handle(client(net.base), slot)
        val reader = call(h, "stream", null, null).asInstanceOf[InputStream]
        same("bytes", net.file(url), readAll(reader))
        same("size", I(SIZE), Helpers.toMapAny(call(reader, "info")).get("size"))
      }

      add("stream() fails on its last read when bytes are missing") { net =>
        val (_, h) = handle(client(net.base, om(), om("system" -> om("fetch" -> shortFetch()))), slot)
        val reader = call(h, "stream", null, null).asInstanceOf[InputStream]
        same("code", "binary_truncated", code(readAll(reader)))
      }

      add("pipe() writes into a callback and an OutputStream") { net =>
        val (ent, h) = handle(client(net.base), slot)
        val got = new ByteArrayOutputStream()
        val back = call(h, "pipe", ((chunk: Array[Byte]) => got.write(chunk)), null, null)
        check(back eq ent, "pipe did not resolve to the entity")
        same("callback", net.file(url), got.toByteArray)
        val written = new ByteArrayOutputStream()
        call(h, "pipe", written, null, null)
        same("stream", net.file(url), written.toByteArray)
      }
    }
    else {
      add("stream() and pipe() name the stream plugin") { net =>
        val (_, h) = handle(client(net.base), slot)
        for (err <- Seq(refused(call(h, "stream", null, null)),
            refused(call(h, "pipe", ((_: Array[Byte]) => ()), null, null)))) {
          same("code", "binary_feature_inactive", err.code)
          check(err.msg.contains("stream plugin"), err.msg)
        }
      }
    }

    if (has("fs")) {
      add("save() writes the file whole, owner-only, and never over one") { net =>
        val dir = tmpdir()
        val file = dir.resolve("out.bin")
        val (ent, h) = handle(client(net.base), slot)
        check(call(h, "save", file.toString, null, null) eq ent, "save did not resolve to the entity")
        same("file", net.file(url), Files.readAllBytes(file))
        if (dir.getFileSystem.supportedFileAttributeViews.contains("posix")) {
          same("mode", "rw-------", PosixFilePermissions.toString(Files.getPosixFilePermissions(file)))
        }
        Files.write(file, "mine".getBytes)
        net.reset()
        same("code", "binary_exists", code(call(h, "save", file.toString, null, null)))
        same("kept", "mine", new String(Files.readAllBytes(file)))
        same("arrived", I(0), I(net.arrived()))
        call(h, "save", file.toString, om("overwrite" -> B(true)), null)
        same("file", net.file(url), Files.readAllBytes(file))
        check(!listing(dir).exists(_.endsWith(".part")), "a partial file was left: " + listing(dir))
      }

      for ((kind, longName) <- Seq("ASCII" -> "n" * 255, "multi-byte" -> "\u20ac" * 85)) {
        val caseName = "save() to a 255-byte " + kind + " name completes and leaves no partial file"
        add(caseName) { net =>
          val dir = tmpdir()
          val held = try { Files.delete(Files.createFile(dir.resolve(longName))); true }
          catch { case _: Exception => false }
          if (!held) println("skip " + label + ": " + caseName + ": the file system holds no such name")
          else {
            val file = dir.resolve(longName)
            val (ent, h) = handle(client(net.base), slot)
            check(call(h, "save", file.toString, null, null) eq ent, "save did not resolve to the entity")
            same("file", net.file(url), Files.readAllBytes(file))
            check(!listing(dir).exists(_.endsWith(".part")), "a partial file was left: " + listing(dir))
          }
        }
      }

      add("save() never writes through a link") { net =>
        val dir = tmpdir()
        val aim = dir.resolve("aim.txt")
        Files.write(aim, "kept".getBytes)
        val link = dir.resolve("link.bin")
        val made = try { Files.createSymbolicLink(link, aim); true } catch { case _: Exception => false }
        if (made) {
          val (_, h) = handle(client(net.base), slot)
          same("code", "binary_path_refused", code(call(h, "save", link.toString, om("overwrite" -> B(true)), null)))
          same("aim", "kept", new String(Files.readAllBytes(aim)))
          same("arrived", I(0), I(net.arrived()))
        }
      }

      add("a failed save leaves no partial file") { net =>
        val dir = tmpdir()
        val (_, h) = handle(client(net.base, om(), om("system" -> om("fetch" -> shortFetch()))), slot)
        same("code", "binary_truncated", code(call(h, "save", dir.resolve("x.bin").toString, null, null)))
        same("dir", Nil, listing(dir))
      }

      add("an undeclared length past size.max fails, and leaves no partial file") { net =>
        net.fault = "chunked"
        val dir = tmpdir()
        val (_, h) = handle(client(net.base, om("size" -> om("max" -> I(100)))), slot)
        same("code", "binary_too_large", code(call(h, "save", dir.resolve("x.bin").toString, null, null)))
        same("dir", Nil, listing(dir))
      }

      add("a cancelled save leaves no partial file") { net =>
        net.fault = "stall"
        val dir = tmpdir()
        val signal = new java.util.concurrent.CompletableFuture[Object]()
        val (_, h) = handle(client(net.base), slot)
        val err = refused(call(h, "save", dir.resolve("x.bin").toString, null,
          om("signal" -> signal, "progress" -> ((_: JMap[String, Object]) => signal.cancel(true)))))
        same("code", "request_aborted", err.code)
        same("dir", Nil, listing(dir))
      }

      for ((named, expected) <- Seq(("../../etc/passwd", "passwd"), ("/abs/x.wav", "x.wav"),
          ("C:\\dir\\y.wav", "y.wav"), ("CON.wav", "_CON.wav"), ("a\u0001b\r\n.wav", "ab.wav"), ("..", null))) {
        add("saveInto() makes the name " + named.replace("\r", "\\r").replace("\n", "\\n")
            .replace("\u0001", "\\u0001") + " safe") { net =>
          net.name = named
          val dir = tmpdir()
          val (_, h) = handle(client(net.base), slot)
          if (expected == null) {
            same("code", "binary_path_refused", code(call(h, "saveInto", dir.toString, null, null)))
            call(h, "saveInto", dir.toString, om("name" -> "mine.bin"), null)
            same("dir", Seq("mine.bin"), listing(dir))
          }
          else {
            call(h, "saveInto", dir.toString, null, null)
            same("dir", Seq(expected), listing(dir))
            same("file", net.file(url), Files.readAllBytes(dir.resolve(expected)))
          }
        }
      }
    }
    else {
      add("save() and saveInto() name the fs plugin") { net =>
        val (_, h) = handle(client(net.base), slot)
        for (err <- Seq(refused(call(h, "save", "x", null, null)), refused(call(h, "saveInto", ".", null, null)))) {
          same("code", "binary_feature_inactive", err.code)
          check(err.msg.contains("fs plugin"), err.msg)
        }
      }
    }

    out.toSeq
  }

  private def writeCases(slot: Slot): Seq[BinaryCase] = {
    val label = slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val out = scala.collection.mutable.ArrayBuffer[BinaryCase]()
    def add(name: String)(run: Net => Unit): Unit = out += BinaryCase(label + ": " + name, run)
    val content = ("RIFF\u0000\u00ff" + label + "\r\n--").getBytes(Latin1)

    add("put() sends bytes and resolves to the entity") { net =>
      val sdk = client(net.base)
      val (ent, h) = handle(sdk, slot)
      check(call(h, "put", sdk.binary.bytes(content), null, null) eq ent, "put did not resolve to the entity")
      same("body", content, net.at(0).body)
      same("etag", "\"v2\"", info(h).get("etag"))
    }

    add("info() answers after a collection while the entity lives") { net =>
      val sdk = client(net.base)
      val (ent, h) = handle(sdk, slot)
      call(h, "put", sdk.binary.bytes(content), null, null)
      for (_ <- 1 to 3) { System.gc(); Thread.sleep(20) }
      same("etag", "\"v2\"", info(h).get("etag"))
      check(ent != null, "the entity is gone")
    }

    if (has("stream")) {
      add("G1 the transport sees a write transfer, and no reopen for a stream") { net =>
        val seen = new ArrayList[JMap[String, Object]]()
        val recording: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) => {
          seen.add(fetchdef)
          fetchdef.get("body") match { case in: InputStream => in.readAllBytes(); case _ => }
          val js: Supplier[Object] = () => om("id" -> "p1")
          om("status" -> I(200), "statusText" -> "OK", "headers" -> om(), "json" -> js, "body" -> "{}")
        }
        val sdk = client(net.base, om(), om("system" -> om("fetch" -> recording)))
        val (_, h) = handle(sdk, slot)
        call(h, "put", sdk.binary.stream(Iterator(content)), null, null)
        val t = Helpers.toMapAny(seen.get(0).get("transfer"))
        same("direction", "write", t.get("direction"))
        same("slot", slot.slot, t.get("slot"))
        check(!seen.get(0).containsKey("reopen"), "a stream source offered a reopen")
      }

      add("a stream that holds no bytes arrives with a length of zero") { net =>
        val sdk = client(net.base)
        call(handle(sdk, slot)._2, "put", sdk.binary.stream(Iterator.empty[Array[Byte]], 0L), null, null)
        same("body", Array.emptyByteArray, net.at(0).body)
        same("content-length", "0", net.at(0).headers.getOrElse("content-length", null))
      }

      add("G3 a source that breaks mid-send fails as the source's, naming what failed, never its text") { net =>
        val sdk = client(net.base, om("idle" -> I(5000), "connect" -> I(5000)))
        val (_, h) = handle(sdk, slot)
        val broken = Iterator.tabulate(3) { i =>
          if (0 == i) new Array[Byte](65536) else throw new RuntimeException("the source broke mid-send")
        }
        val err = try { call(h, "put", sdk.binary.stream(broken), null, null); null } catch { case e: Throwable => unwrapped(e) }
        check(err != null && String.valueOf(err.getMessage).contains("The stream source failed while it was sent (RuntimeException)."),
          String.valueOf(err))
        check(!String.valueOf(err.getMessage).contains("the source broke mid-send"), String.valueOf(err))
      }

      add("G5 a stream source moves past limit.buffer") { net =>
        val sdk = client(net.base, om(), om("limit" -> om("buffer" -> I(1024))))
        val (_, h) = handle(sdk, slot)
        call(h, "put", sdk.binary.stream(Iterator.fill(64)(new Array[Byte](512))), null, null)
        same("arrived", I(32768), I(net.at(0).body.length))
      }
    }

    if (has("fs")) {
      add("G2 the transport sees a reopen for a file, and it reads the file") { net =>
        val file = tmpdir().resolve("g2.bin")
        Files.write(file, content)
        var reopened: Array[Byte] = null
        val recording: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) => {
          fetchdef.get("body") match { case in: InputStream => in.readAllBytes(); case _ => }
          fetchdef.get("reopen") match {
            case r: Supplier[_] => reopened = r.get().asInstanceOf[InputStream].readAllBytes()
            case _ =>
          }
          val js: Supplier[Object] = () => om("id" -> "p1")
          om("status" -> I(200), "statusText" -> "OK", "headers" -> om(), "json" -> js, "body" -> "{}")
        }
        val sdk = client(net.base, om(), om("system" -> om("fetch" -> recording)))
        val (_, h) = handle(sdk, slot)
        call(h, "put", sdk.binary.path(file.toString), null, null)
        same("reopen", content, reopened)
      }
    }

    add("a string is content, never a path") { net =>
      val (_, h) = handle(client(net.base), slot)
      call(h, "put", "/etc/passwd", null, null)
      same("body", "/etc/passwd", new String(net.at(0).body, StandardCharsets.UTF_8))
    }

    add("put() is conditional") { net =>
      val sdk = client(net.base)
      val (_, h) = handle(sdk, slot)
      same("status", I(412), I(refused(call(h, "put", sdk.binary.bytes(content), om("ifMatch" -> "\"other\""), null)).status))
      call(h, "put", sdk.binary.bytes(content), om("ifMatch" -> ETAG), null)
      same("if-match", ETAG, net.at(1).headers.getOrElse("if-match", null))
      same("status", I(412), I(refused(call(h, "put", sdk.binary.bytes(content), om("ifNoneMatch" -> "*"), null)).status))
    }

    add("write: false refuses before any request, by handle and by operation") { net =>
      val sdk = client(net.base, om("write" -> B(false)))
      val (ent, h) = handle(sdk, slot)
      same("handle", "binary_denied", code(call(h, "put", sdk.binary.bytes(content), null, null)))
      val args = merge(params(slot.point), select(slot.slot), om("$body" -> sdk.binary.bytes(content)))
      same("operation", "binary_denied", code(slot.op match {
        case "create" => ent.create(args, null)
        case "patch" => ent.patch(args, null)
        case _ => ent.update(args, null)
      }))
      same("arrived", I(0), I(net.arrived()))
    }

    if (has("digest")) {
      add("put() sends a digest of the content") { net =>
        val sdk = client(net.base)
        val (_, h) = handle(sdk, slot)
        call(h, "put", sdk.binary.bytes(content), om("digest" -> "sha-256"), null)
        same("repr-digest", sha("sha-256", content), net.at(0).headers.getOrElse("repr-digest", null))
      }
    }

    if (has("fs")) {
      add("put() streams a file named in code") { net =>
        val file = tmpdir().resolve("up.bin")
        Files.write(file, content)
        val sdk = client(net.base)
        val (_, h) = handle(sdk, slot)
        val seen = new ArrayList[JMap[String, Object]]()
        call(h, "put", sdk.binary.path(file.toString), null,
          om("progress" -> ((p: JMap[String, Object]) => { seen.add(p); () })))
        same("body", content, net.at(0).body)
        same("content-length", String.valueOf(content.length), net.at(0).headers.getOrElse("content-length", null))
        same("count", I(content.length), seen.get(seen.size() - 1).get("count"))
      }

      add("a file that holds no bytes arrives with a length of zero") { net =>
        val file = tmpdir().resolve("empty.bin")
        Files.write(file, Array.emptyByteArray)
        val sdk = client(net.base)
        call(handle(sdk, slot)._2, "put", sdk.binary.path(file.toString), null, null)
        same("body", Array.emptyByteArray, net.at(0).body)
        same("content-length", "0", net.at(0).headers.getOrElse("content-length", null))
      }

      add("a failed upload of a file carries neither its bytes nor its path") { net =>
        val file = tmpdir().resolve("secret-name.bin")
        Files.write(file, content)
        val sdk = client(net.base)
        val (_, h) = handle(sdk, slot)
        val err = refused(call(h, "put", sdk.binary.path(file.toString), om("ifMatch" -> "\"other\""), null))
        val trace = new java.io.StringWriter()
        err.printStackTrace(new java.io.PrintWriter(trace))
        val text = err.toString + err.getMessage + trace.toString
        check(!text.contains(label), text)
        check(!text.contains("secret-name"), text)
      }
    }
    else {
      add("binary.path() names the fs plugin") { net =>
        val err = refused(client(net.base).binary.path("x"))
        same("code", "binary_feature_inactive", err.code)
        check(err.msg.contains("fs plugin"), err.msg)
      }
    }

    if (has("stream")) {
      add("put() streams a source once, and refuses it spent") { net =>
        val sdk = client(net.base)
        val (_, h) = handle(sdk, slot)
        val src = sdk.binary.stream(Iterator(java.util.Arrays.copyOfRange(content, 0, 3),
          java.util.Arrays.copyOfRange(content, 3, content.length)))
        call(h, "put", src, null, null)
        same("body", content, net.at(0).body)
        same("code", "binary_source_spent", code(call(h, "put", src, null, null)))
      }
    }
    else {
      add("binary.stream() names the stream plugin") { net =>
        val err = refused(client(net.base).binary.stream(Iterator.empty))
        same("code", "binary_feature_inactive", err.code)
        check(err.msg.contains("stream plugin"), err.msg)
      }
    }

    out.toSeq
  }

  private def multipartCases(slot: Slot): Seq[BinaryCase] = {
    val label = slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val rb = Helpers.toMapAny(slot.point.get("body"))
    val field = listOf(rb.get("fields")).find(f => java.lang.Boolean.TRUE == prop(f, "binary"))
      .map(f => prop(f, "name").asInstanceOf[String]).get
    val content = ("part\u0000\u00ff" + label).getBytes(Latin1)
    Seq(BinaryCase(label + ": a multipart body carries its file part", net => {
      val sdk = client(net.base)
      val src =
        if (has("fs")) {
          val file = tmpdir().resolve("part.bin")
          Files.write(file, content)
          sdk.binary.path(file.toString, null, "application/octet-stream")
        }
        else if (has("stream")) sdk.binary.stream(Iterator(content), -1L, "part.bin")
        else sdk.binary.bytes(content, "part.bin")
      val ent = entity(sdk, slot.entity)
      val args = merge(params(slot.point), select(slot.slot), om(field -> src))
      slot.op match {
        case "create" => ent.create(args, null)
        case "patch" => ent.patch(args, null)
        case _ => ent.update(args, null)
      }
      val body = new String(net.at(0).body, Latin1)
      check(body.contains("filename=\"part.bin\""), body)
      check(body.contains(new String(content, Latin1)), body)
    }))
  }

  private var writers: Seq[Slot] = Nil

  private def writer(read: Slot): Option[Slot] = writers.find(w => w.entity == read.entity && w.slot == read.slot)

  private def seedOf(slot: String): Array[Byte] = Array.tabulate[Byte](1000)(i => ((i * 13 + slot.length) & 255).toByte)

  // What a call answers on a thread of its own, within 20 seconds.
  private def apart[T](run: => T): T = {
    val made = new FutureTask[T](() => run)
    val maker = new Thread(made)
    maker.setDaemon(true)
    maker.start()
    made.get(20, TimeUnit.SECONDS)
  }

  // A chunk another thread makes when it is asked for, as a pipe's are: the
  // lock a request holds admits its own thread again.
  private def asked(chunk: => Array[Byte]): Iterator[Array[Byte]] =
    Iterator.single(()).map(_ => apart(chunk))

  // The binary feature against the test feature's byte store, offline.
  private def storeCases(read: Seq[Slot]): Seq[(String, () => Unit)] = read.flatMap { slot =>
    val label = "store " + slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val media = Helpers.toMapAny(slot.point.get("response")).get("media").asInstanceOf[String]
    val seed = seedOf(slot.slot)
    val values = new ArrayList[Object]()
    seed.foreach(b => values.add(I(b & 0xff)))
    def seeded(content: Object, faults: JMap[String, Object] = null): ProjectNameSDK = {
      val id = params(slot.point).values().toArray.headOption.map(String.valueOf).getOrElse("p1")
      val testopts = om(
        "entity" -> om(slot.entity -> om(id -> merge(om("id" -> id), params(slot.point)))),
        "binary" -> om(slot.entity -> om(id -> om((if ("" == slot.slot) "$body" else slot.slot) -> content))))
      val binary = om("active" -> B(true))
      if (faults != null) {
        testopts.put("net", om("body" -> faults))
        binary.put("attempts", I(1))
      }
      ProjectNameSDK.testSDK(testopts, SdkTestSupport.atPath(om("feature" -> om("binary" -> binary))))
    }
    def mock(seedopts: (String, Object)*): ProjectNameSDK =
      seeded(merge(om("data" -> values, "type" -> media), om(seedopts*)))
    val out = scala.collection.mutable.ArrayBuffer[(String, () => Unit)]()
    def add(name: String)(run: => Unit): Unit = out += ((label + ": " + name, () => run))

    add("S1 bytes() reads the seed") {
      val (_, h) = handle(mock(), slot)
      same("bytes", seed, bytes(h))
      same("size", I(1000), info(h).get("size"))
      same("etag", I(34), I(String.valueOf(info(h).get("etag")).length))
      same("verified", B(has("digest")), prop(info(h).get("digest"), "verified"))
    }
    add("S2 ranges") {
      val (_, h) = handle(mock(), slot)
      same("start", java.util.Arrays.copyOfRange(seed, 10, 15), bytes(h, om("range" -> om("start" -> I(10), "length" -> I(5)))))
      val r = Helpers.toMapAny(info(h).get("range"))
      same("range", "10 14 1000", String.valueOf(r.get("start")) + " " + r.get("end") + " " + r.get("total"))
      same("last", java.util.Arrays.copyOfRange(seed, 996, 1000), bytes(h, om("range" -> om("last" -> I(4)))))
    }
    add("S3 ifMatch") {
      val (_, h) = handle(mock(), slot)
      bytes(h)
      val etag = info(h).get("etag")
      same("match", seed, bytes(h, om("ifMatch" -> etag)))
      same("other", I(412), I(refused(bytes(h, om("ifMatch" -> "\"other\""))).status))
    }
    add("S4 a seeded digest that does not match") {
      val wrong = "sha-256=:" + Base64.getEncoder.encodeToString(
        MessageDigest.getInstance("SHA-256").digest("not the content".getBytes)) + ":"
      val (_, h) = handle(mock("digest" -> wrong), slot)
      if (has("digest")) same("code", "binary_digest_mismatch", code(bytes(h)))
      else {
        bytes(h)
        same("verified", B(false), prop(info(h).get("digest"), "verified"))
      }
    }
    add("S10 a slot seeded with no type answers the type the operation declares") {
      val (_, h) = handle(seeded(values), slot)
      same("bytes", seed, bytes(h))
      same("type", media, info(h).get("type"))
    }
    if (has("stream")) add("S5 stream() and pipe()") {
      val (_, h) = handle(mock(), slot)
      same("stream", seed, readAll(call(h, "stream", null, null).asInstanceOf[InputStream]))
      val got = new ByteArrayOutputStream()
      call(h, "pipe", ((chunk: Array[Byte]) => got.write(chunk)), null, null)
      same("pipe", seed, got.toByteArray)
    }
    if (has("fs")) add("S6 save()") {
      val (ent, h) = handle(mock(), slot)
      val file = tmpdir().resolve("s6.bin")
      check(call(h, "save", file.toString, null, null) eq ent, "save did not resolve to the entity")
      same("file", seed, Files.readAllBytes(file))
    }
    writer(slot).foreach { w =>
      add("S7 a conditional put, then read back") {
        val sdk = mock()
        val (_, rh) = handle(sdk, slot)
        val (_, wh) = handle(sdk, w)
        bytes(rh)
        val etag = info(rh).get("etag")
        val next = "next content".getBytes
        same("other", I(412), I(refused(call(wh, "put", sdk.binary.bytes(next), om("ifMatch" -> "\"other\""), null)).status))
        same("none", I(412), I(refused(call(wh, "put", sdk.binary.bytes(next), om("ifNoneMatch" -> "*"), null)).status))
        call(wh, "put", sdk.binary.bytes(next), om("ifMatch" -> etag), null)
        same("read back", next, bytes(rh))
        check(etag != info(rh).get("etag"), "the etag did not change")
      }
      add("a fault inside a body strikes the next read, not the answer to a put()") {
        val sdk = seeded(om("data" -> values, "type" -> media), om("cut" -> om("after" -> I(3))))
        val next = "next content".getBytes
        call(handle(sdk, w)._2, "put", sdk.binary.bytes(next), null, null)
        val (_, rh) = handle(sdk, slot)
        same("cut", "binary_truncated", code(bytes(rh)))
        same("read back", next, bytes(rh))
      }
      if (has("digest")) add("S8 a put with a digest is accepted") {
        val sdk = mock()
        call(handle(sdk, w)._2, "put", sdk.binary.bytes("digested".getBytes), om("digest" -> "sha-256"), null)
        same("read back", "digested".getBytes, bytes(handle(sdk, slot)._2))
      }
      if (has("stream")) add("S9 a stream put, read back whole") {
        val sdk = mock()
        call(handle(sdk, w)._2, "put", sdk.binary.stream(Iterator("two ".getBytes, "chunks".getBytes)), null, null)
        same("read back", "two chunks".getBytes, bytes(handle(sdk, slot)._2))
      }
      if (has("stream")) add("S11 a put whose source reads from the same client, read back whole") {
        val sdk = mock()
        val copied = asked(bytes(handle(sdk, slot)._2)) ++ Iterator(" more".getBytes)
        apart(call(handle(sdk, w)._2, "put", sdk.binary.stream(copied), null, null))
        same("read back", seed ++ " more".getBytes, bytes(handle(sdk, slot)._2))
      }
    }
    out.toSeq
  }

  private def storePartCases(slot: Slot): Seq[(String, () => Unit)] = {
    if (!has("stream")) return Nil
    val field = listOf(Helpers.toMapAny(slot.point.get("body")).get("fields"))
      .find(f => java.lang.Boolean.TRUE == prop(f, "binary")).map(f => prop(f, "name").asInstanceOf[String]).get
    Seq(("store " + slot.entity + "." + slot.op +
      ": S12 a file part whose source writes with the same client is stored whole", () => {
      val sdk = ProjectNameSDK.testSDK(om("entity" -> om(slot.entity -> om("p1" -> params(slot.point)))),
        SdkTestSupport.atPath(om("feature" -> om("binary" -> om("active" -> B(true))))))
      def write(chunks: Iterator[Array[Byte]]): SdkEntity = {
        val src = sdk.binary.stream(chunks, -1L, "part.bin")
        val args = merge(params(slot.point), select(slot.slot), om(field -> src))
        val ent = entity(sdk, slot.entity)
        (slot.op match {
          case "create" => ent.create(args, null)
          case "patch" => ent.patch(args, null)
          case _ => ent.update(args, null)
        }).asInstanceOf[SdkEntity]
      }
      val copied = Iterator("whole ".getBytes) ++ asked {
        write(Iterator("other".getBytes))
        "part".getBytes
      }
      val id = String.valueOf(prop(apart(write(copied)).data(), "id"))
      val store = sdk.features.toArray.collectFirst { case t: TestFeature => t.slots() }.get
      same("size", I(10), prop(prop(prop(store.get(slot.entity), id), field), "size"))
    }))
  }

  // ---- the hardening and transport blocks ----

  // Every directory a case makes, removed however the run ends.
  private val made = new java.util.concurrent.ConcurrentLinkedQueue[Path]()

  private def scratch(): Path = tmpdir()

  def removeAll(): Unit = {
    var d = made.poll()
    while (d != null) {
      try {
        val walk = Files.walk(d)
        try walk.sorted(java.util.Comparator.reverseOrder[Path]()).forEach(p => try Files.deleteIfExists(p) catch { case _: Exception => })
        finally walk.close()
      }
      catch { case _: Exception => }
      d = made.poll()
    }
  }

  // A body read a chunk at a time; it fails with `broken` once its chunks run
  // out, and counts what was pulled and each first close.
  final class Chunked(chunks: Seq[Array[Byte]], broken: String, script: Script) extends InputStream {
    private val q = scala.collection.mutable.Queue[Array[Byte]](chunks*)
    private var current: Array[Byte] = Array.emptyByteArray
    private var at = 0
    @volatile private var closed = false
    def isClosed: Boolean = closed
    override def read(): Int = {
      val one = new Array[Byte](1)
      if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
    }
    override def read(buf: Array[Byte], off: Int, len: Int): Int = {
      if (closed) throw new java.io.IOException("closed")
      if (0 == len) return 0
      if (at >= current.length) {
        if (q.isEmpty) {
          if (broken != null) throw new java.io.IOException(broken)
          return -1
        }
        current = q.dequeue()
        at = 0
        script.pulled.incrementAndGet()
      }
      val n = Math.min(len, current.length - at)
      System.arraycopy(current, at, buf, off, n)
      at += n
      n
    }
    override def close(): Unit = if (!closed) { closed = true; script.cancels.incrementAndGet() }
  }

  // A scripted system.fetch: each call answered by the case's script.
  final class Script {
    @volatile var answer: (Int, String, JMap[String, Object]) => Object = (_, _, _) => null
    val defs = new ArrayList[(String, JMap[String, Object])]()
    val calls = new java.util.concurrent.atomic.AtomicInteger()
    val cancels = new java.util.concurrent.atomic.AtomicInteger()
    val pulled = new java.util.concurrent.atomic.AtomicInteger()
    val fetch: BiFunction[String, JMap[String, Object], Object] = (url, d) => {
      val n = calls.incrementAndGet()
      defs.synchronized(defs.add((url, d)))
      answer(n, url, d)
    }

    def reply(media: String, chunks: Seq[Array[Byte]], status: Int = 200, headers: Seq[(String, String)] = Nil,
        broken: String = null, extra: Seq[(String, Object)] = Nil): JMap[String, Object] = {
      val hs = new LinkedHashMap[String, Object]()
      if (media != null) hs.put("content-type", media)
      headers.foreach { case (k, v) => hs.put(k, v) }
      val json: Supplier[Object] = () => SCALAPACKAGE.utility.Json.parse("{\"id\":\"p1\"}")
      merge(om("status" -> I(status), "statusText" -> "OK", "headers" -> hs, "json" -> json,
        "stream" -> new Chunked(chunks, broken, this)), om(extra*))
    }

    def record(): JMap[String, Object] = {
      val json: Supplier[Object] = () => SCALAPACKAGE.utility.Json.parse("{\"id\":\"p1\"}")
      om("status" -> I(200), "statusText" -> "OK", "headers" -> om("content-type" -> "application/json"),
        "json" -> json, "body" -> "{\"id\":\"p1\"}")
    }

    def lastDef: JMap[String, Object] = defs.synchronized(defs.get(defs.size - 1)._2)
  }

  private def sclient(script: Script, opts: JMap[String, Object] = om(), sdkopts: JMap[String, Object] = om()): ProjectNameSDK =
    client("http://api.test", opts, merge(om("system" -> om("fetch" -> script.fetch)), sdkopts))

  private def drain(body: Object): Array[Byte] = body match {
    case in: InputStream => in.readAllBytes()
    case b: Array[Byte] => b
    case s: String => s.getBytes(StandardCharsets.UTF_8)
    case _ => Array.emptyByteArray
  }

  private def mediaOf(slot: Slot): String = prop(slot.point.get("response"), "media") match {
    case s: String => s
    case _ => "application/octet-stream"
  }

  private def shown(e: SdkError): String = e.getMessage + " " + String.valueOf(e.result) + " " + String.valueOf(e.spec)

  private def contains(hay: String, needle: String): Boolean = hay != null && hay.contains(needle)

  private def raising: JMap[String, Object] = om("progress" -> ((_: JMap[String, Object]) => throw new RuntimeException("CALLER-CALLBACK")))

  // Hands a call a stream that gives nothing and never ends, and a signal set after 30 ms.
  private def endsAtOnce(run: (InputStream, JMap[String, Object]) => Any): Unit = {
    val never = new java.util.concurrent.CountDownLatch(1)
    val stalled = new InputStream {
      def read(): Int = { never.await(30, java.util.concurrent.TimeUnit.SECONDS); -1 }
    }
    val signal = new java.util.concurrent.CompletableFuture[Void]()
      .completeOnTimeout(null, 30, java.util.concurrent.TimeUnit.MILLISECONDS)
    val began = System.nanoTime()
    val e = refused(run(stalled, om("signal" -> signal)))
    never.countDown()
    same("code", "request_aborted", e.code)
    check(System.nanoTime() - began < 5000000000L, "the call waited for its stream")
  }

  private def B8(s: String): Array[Byte] = s.getBytes(StandardCharsets.UTF_8)

  private def fifo(dir: Path, name: String): Path = {
    val p = dir.resolve(name)
    try {
      val made = new ProcessBuilder("mkfifo", p.toString).redirectErrorStream(true).start()
      if (made.waitFor() == 0 && Files.exists(p)) p else null
    }
    catch { case _: Exception => null }
  }

  private def savedInto(script: Script, slot: Slot, disposition: String): (Seq[String], SdkError) = {
    val dir = scratch()
    script.answer = (_, _, _) => script.reply(mediaOf(slot), Seq(B8("abc")), headers = Seq("content-disposition" -> disposition))
    val (_, h) = handle(sclient(script), slot)
    try { call(h, "saveInto", dir.toString, null, null); (listing(dir), null) }
    catch { case e: SdkError => (listing(dir), e) }
  }

  // In a frame of its own, so that no local of the caller keeps the entity.
  private var readers: Seq[Slot] = Nil

  private def readThenForget(sdk: ProjectNameSDK, r: Slot): java.lang.ref.WeakReference[Object] = {
    val (ent, h) = handle(sdk, r)
    bytes(h)
    new java.lang.ref.WeakReference[Object](ent)
  }

  private def hardeningCases(r: Option[Slot], w: Option[Slot], m: Option[Slot]): Seq[(String, Script => Unit)] = {
    val out = scala.collection.mutable.ArrayBuffer[(String, Script => Unit)]()
    def add(name: String)(run: Script => Unit): Unit = out += ((name, run))

    r.foreach { r =>
      val media = mediaOf(r)
      val body = Array.tabulate[Byte](5000)(i => i.toByte)

      add("H1: a 204, a 300 and a redirect past the hop limit are their status errors") { s =>
        for ((status, loc) <- Seq((204, null), (300, null), (302, "/again"))) {
          s.answer = (_, _, _) => s.reply(media, Nil, status = status,
            headers = if (loc == null) Nil else Seq("location" -> loc))
          val (_, h) = handle(sclient(s), r)
          val e = refused(bytes(h))
          same("code", "request_status", e.code)
          same("status " + status, I(status), I(e.status))
        }
        same("hops", I(1 + 1 + 6), I(s.calls.get))
      }

      if (has("fs")) add("H1: a 304 to a conditional save leaves the file and creates nothing") { s =>
        val dir = scratch()
        val path = dir.resolve("kept.bin")
        Files.write(path, B8("mine"))
        s.answer = (_, _, _) => s.reply(media, Nil, status = 304, headers = Seq("etag" -> ETAG))
        val (_, h) = handle(sclient(s), r)
        val e = refused(call(h, "save", path.toString, om("overwrite" -> B(true), "ifNoneMatch" -> ETAG), null))
        same("code", "request_status", e.code)
        same("304", I(304), I(e.status))
        same("kept", "mine", new String(Files.readAllBytes(path), StandardCharsets.UTF_8))
        same("listing", Seq("kept.bin"), listing(dir))
        check(1 <= s.cancels.get, "the body was not released")
      }

      add("H2: a Content-Range other than the range asked, or unparsable, is refused") { s =>
        def ask(start: Int, last: Int = 0) = om("range" -> (if (0 < last) om("last" -> I(last))
          else om("start" -> I(start), "length" -> I(10))))
        for ((opts, cr) <- Seq((ask(0, 10), "bytes 0-9/*"), (ask(0), "bytes 0-9/5"), (ask(0), "bytes 0-9/9"),
            (ask(5), "bytes 5-2/*"), (ask(5), "bytes 5-2/3"), (ask(0), "bytes 0x0-9/10"), (ask(0), "bytes +0-9/10"),
            (ask(0), "bytes 0-9/99999999999999999999"), (ask(0), "bytes 0-99999999999999999999/*"),
            (ask(0), "bytes 0-9"), (ask(0), "Bytes 0-9/10"), (ask(0), "bytes  0-9/10"), (ask(0), "bytes 0-1_0/20"))) {
          s.answer = (_, _, _) => s.reply(media, Seq(Array.fill[Byte](10)('x')), status = 206, headers = Seq("content-range" -> cr))
          val (_, h) = handle(sclient(s), r)
          same("code for " + cr, "binary_truncated", code(bytes(h, opts)))
        }
        s.answer = (_, _, _) => s.reply(media, Seq(Array.fill[Byte](10)('x')), status = 206, headers = Seq("content-range" -> "bytes 0-9/10"))
        val (_, h) = handle(sclient(s), r)
        same("read", Array.fill[Byte](10)('x'), bytes(h, ask(0)))
      }

      add("H3: a Content-Length not all digits is undeclared; one that does not fit is too large") { s =>
        for (len <- Seq("0x10", "+16", "1e1", "1_6")) {
          s.answer = (_, _, _) => s.reply(media, Seq(Array.fill[Byte](100)('y')), headers = Seq("content-length" -> len))
          val (_, h) = handle(sclient(s), r)
          same("whole for " + len, Array.fill[Byte](100)('y'), bytes(h))
        }
        s.answer = (_, _, _) => s.reply(media, Seq(Array.fill[Byte](100)('y')), headers = Seq("content-length" -> "99999999999999999999"))
        val (_, h) = handle(sclient(s), r)
        val e = refused(bytes(h))
        same("code", "binary_too_large", e.code)
        check(contains(e.getMessage, "does not fit a safe integer"), e.getMessage)
      }

      add("H4: a body that ends before its declared length is binary_truncated, its cause unseen") { s =>
        s.answer = (_, _, _) => s.reply(media, Seq(body.take(1000)), headers = Seq("content-length" -> "5000"),
          broken = "SOCKET-SECRET reset")
        val (_, h) = handle(sclient(s), r)
        val e = refused(bytes(h))
        same("code", "binary_truncated", e.code)
        check(contains(e.getMessage, "The transfer stopped after 1000 of 5000 bytes."), e.getMessage)
        check(!contains(shown(e), "SOCKET-SECRET"), shown(e))
        check(1 <= s.cancels.get, "the body was not released")
      }

      add("H5: a numeric option out of range takes its default; a range past 2^53 is invalid") { s =>
        for (v <- Seq[Object](I(-1), java.lang.Double.valueOf(Double.NaN), java.lang.Double.valueOf(Double.PositiveInfinity),
            java.lang.Double.valueOf(1.5), java.lang.Long.valueOf(9007199254740992L))) {
          s.answer = (_, _, _) => s.reply(media, Seq(body))
          val (_, h) = handle(sclient(s, om("size" -> om("max" -> v))), r)
          same("bytes " + v, body, bytes(h))
          if (has("stream")) {
            val got = new ByteArrayOutputStream()
            call(h, "pipe", ((c: Array[Byte]) => got.write(c)), null, null)
            same("pipe " + v, body, got.toByteArray)
          }
        }
        val before = s.calls.get
        val (_, h) = handle(sclient(s), r)
        for (range <- Seq(om("start" -> java.lang.Long.valueOf(9007199254740991L), "length" -> I(2)),
            om("last" -> java.lang.Double.valueOf(1e300)), om("start" -> I(0), "length" -> java.lang.Double.valueOf(1e300)),
            om("start" -> java.lang.Double.valueOf(1.5), "length" -> I(2)))) {
          same("range " + range, "binary_range_invalid", code(bytes(h, om("range" -> range))))
        }
        same("no request", I(before), I(s.calls.get))
      }

      add("H6: a digest that does not parse fails closed; of two, the last counts") { s =>
        val right = sha("sha-256", body)
        val wrong = sha("sha-256", B8("not the body"))
        def answer(repr: String): Unit = s.answer = (_, _, _) => s.reply(media, Seq(body), headers = Seq("repr-digest" -> repr))
        answer("sha-256=:not base64!:")
        val (_, h) = handle(sclient(s), r)
        val e = refused(bytes(h))
        same("code", "binary_digest_mismatch", e.code)
        check(contains(e.getMessage, "The server's sha-256 digest is not a base64 value."), e.getMessage)
        answer("sha-512=:abc:, " + right)
        same("a bad sha-512", "binary_digest_mismatch", code(bytes(h)))
        if (has("digest")) {
          answer(wrong + ", " + right)
          same("the last counts", body, bytes(h))
          answer(right + ", " + wrong)
          same("the last counts, wrong", "binary_digest_mismatch", code(bytes(h)))
        }
      }

      add("H7: an error answer to a file point is read to 64 KiB, the rest cancelled") { s =>
        s.answer = (_, _, _) => s.reply("application/json", Seq.fill(40)(Array.fill[Byte](8192)(' ')), status = 500)
        // A project may start retry for every client: one body serves one attempt.
        val (_, h) = handle(sclient(s, sdkopts = om("feature" -> om("retry" -> om("active" -> B(false))))), r)
        val e = refused(bytes(h))
        same("500", I(500), I(e.status))
        same("pulled", I(8), I(s.pulled.get))
        same("released", I(1), I(s.cancels.get))
      }

      add("H13: the explain record never holds the transfer record") { s =>
        val canary = "CANARY-BYTES-q9w8e7"
        val content = B8(canary + ("z" * 100))
        s.answer = (_, _, _) => s.reply(media, Seq(content))
        val (_, h) = handle(sclient(s), r)
        def look(what: String, explain: JMap[String, Object]): Unit = {
          val fd = Helpers.toMapAny(explain.get("fetchdef"))
          check(fd != null, what + ": no fetchdef")
          check(!fd.containsKey("transfer") && !fd.containsKey("reopen"), what + ": the transfer record")
          check(!contains(String.valueOf(explain), canary), what + ": the canary")
        }
        val explain = om()
        same("bytes", content, bytes(h, null, om("explain" -> explain)))
        look("bytes", explain)
        if (has("stream")) {
          val e2 = om()
          readAll(call(h, "stream", null, om("explain" -> e2)).asInstanceOf[InputStream])
          look("stream", e2)
        }
        if (has("fs")) {
          val e3 = om()
          call(h, "save", scratch().resolve("x.bin").toString, null, om("explain" -> e3))
          look("save", e3)
        }
      }

      add("H16: a refused or abandoned download releases its body") { s =>
        // A project may start retry for every client: one body serves one attempt.
        val once = om("feature" -> om("retry" -> om("active" -> B(false))))
        val (_, h) = handle(sclient(s, sdkopts = once), r)
        def released(what: String, answer: () => Object, run: => Any): Unit = {
          s.cancels.set(0)
          s.answer = (_, _, _) => answer()
          try run catch { case _: SdkError => }
          same(what + " released", I(1), I(s.cancels.get))
        }
        released("304", () => s.reply(media, Seq(B8("x")), status = 304), bytes(h))
        released("a wrong type", () => s.reply("text/html", Seq(B8("x"))), bytes(h))
        released("a 500", () => s.reply(media, Seq(B8("x")), status = 500), bytes(h))
        released("a body that breaks", () => s.reply(media, Seq(B8("x")), broken = "reset"), bytes(h))
        released("a range ignored", () => s.reply(media, Seq(B8("x"))), bytes(h, om("range" -> om("start" -> I(0), "length" -> I(10)))))
        if (has("stream")) released("stream() cancelled", () => s.reply(media, Seq(B8("a"), B8("b"))), {
          val in = call(h, "stream", null, null).asInstanceOf[InputStream]
          in.read()
          in.close()
        })
      }

      add("H17: the feature knows its records weakly") { s =>
        s.answer = (_, _, _) => s.reply(media, Seq(body))
        val sdk = sclient(s)
        val ref = readThenForget(sdk, r)
        s.defs.synchronized(s.defs.clear())
        for (_ <- 1 to 5 if ref.get != null) { System.gc(); Thread.sleep(20) }
        check(ref.get == null, "the entity was kept")
      }

      add("H47: an answer that comes once the transfer timer has lapsed is let go") { s =>
        val shapes = new LinkedHashMap[String, Object]()
        for (shape <- Seq("after the lapse", "at the lapse")) {
          s.cancels.set(0)
          s.answer = (_, _, _) => {
            hold("at the lapse" == shape)
            s.reply(media, Seq(body))
          }
          // A project may start retry for every client: one body serves one attempt.
          val once = om("feature" -> om("retry" -> om("active" -> B(false))))
          val (_, h) = handle(sclient(s, om("connect" -> I(20)), once), r)
          same(shape, "timeout", refused(bytes(h)).code)
          settle(0 < s.cancels.get)
          shapes.put(shape, I(s.cancels.get))
        }
        same("the answers were let go", om("after the lapse" -> I(1), "at the lapse" -> I(1)), shapes)
      }

      if (has("stream")) {
        add("H19: a slow reader holds the download back") { s =>
          s.answer = (_, _, _) => s.reply(media, Seq.fill(10)(Array.fill[Byte](1000)('d')))
          val (_, h) = handle(sclient(s), r)
          val in = call(h, "stream", null, null).asInstanceOf[InputStream]
          in.read(new Array[Byte](10))
          same("pulled", I(1), I(s.pulled.get))
          in.close()
        }

        add("H42: a stream() that was never read is let go by cancel()") { s =>
          for (times <- Seq(1, 2)) {
            s.cancels.set(0)
            s.pulled.set(0)
            s.answer = (_, _, _) => s.reply(media, Seq(B8("a"), B8("b")))
            val (_, h) = handle(sclient(s), r)
            val in = call(h, "stream", null, null)
            for (_ <- 1 to times) call(in, "cancel")
            same("cancelled", I(1), I(s.cancels.get))
            same("unread", I(0), I(s.pulled.get))
            same("nothing after", I(-1), I(in.asInstanceOf[InputStream].read()))
          }
        }

        add("A6: a stream() that fails while it is read is the SDK's error, with its prefix") { s =>
          s.answer = (_, _, _) => s.reply(media, Seq(B8("abc")), headers = Seq("content-length" -> "5000"))
          val (_, h) = handle(sclient(s), r)
          val e = refused(readAll(call(h, "stream", null, null).asInstanceOf[InputStream]))
          val prefix = "ProjectNameSDK: load: "
          same("code", "binary_truncated", e.code)
          check(e.getMessage.startsWith(prefix), e.getMessage)
          check(!e.getMessage.substring(1).contains(prefix), e.getMessage)
        }

        add("A6: a stream() is recorded as handed over, with no byte count") { s =>
          var metrics: JMap[String, Object] = null
          var audit: JMap[String, Object] = null
          val keepM: java.util.function.Consumer[JMap[String, Object]] = m => metrics = m
          val keepA: java.util.function.Consumer[JMap[String, Object]] = a => audit = a
          s.answer = (_, _, _) => s.reply(media, Seq(body))
          val feature = om("binary" -> om("active" -> B(true)))
          if (featured("metrics")) feature.put("metrics", om("active" -> B(true), "sink" -> keepM))
          if (featured("audit")) feature.put("audit", om("active" -> B(true), "sink" -> keepA))
          val sdk = new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> "http://api.test", "auth" -> om("active" -> B(false)),
            "system" -> om("fetch" -> s.fetch), "feature" -> feature)))
          val (_, h) = handle(sdk, r)
          readAll(call(h, "stream", null, null).asInstanceOf[InputStream])
          if (metrics == null || audit == null) println("skip A6 record: this SDK has no metrics and audit features on")
          else {
            check(prop(metrics.get("total"), "bytes") == null, "a byte total: " + metrics)
            same("streamed", B(true), audit.get("streamed"))
            check(audit.get("bytes") == null, "bytes: " + audit)
            bytes(h)
            same("read counted", I(5000), prop(prop(metrics.get("total"), "bytes"), "read"))
            same("bytes", I(5000), audit.get("bytes"))
            check(audit.get("streamed") == null, "streamed: " + audit)
            check(audit.get("via") == null, "via: " + audit)
          }
        }
      }

      add("A11: a slot name is never a key of a plain table") { s =>
        val named = (readers :+ r).map(one => handle(sclient(s), one)._1)
          .find(ent => ent.getClass.getMethods.exists(m => m.getName == "binary" && 1 == m.getParameterCount))
        named match {
          case None => println("skip A11 slot names: no entity here takes a slot name")
          case Some(ent) =>
            val binary = ent.getClass.getMethods.find(m => m.getName == "binary" && 1 == m.getParameterCount).get
            for (name <- Seq("toString", "__proto__", "constructor")) {
              val h = binary.invoke(ent, name)
              same(name, "binary_slot_unknown", code(info(h)))
            }
        }
      }

      add("H20: a supplied fetch is asked not to follow, and its own redirect is refused") { s =>
        s.answer = (_, _, _) => s.reply(media, Seq(body), extra = Seq("redirected" -> B(true)))
        val (_, h) = handle(sclient(s), r)
        val e = refused(bytes(h))
        same("code", "binary_redirect_refused", e.code)
        check(contains(e.getMessage, "the transport followed a redirect itself"), e.getMessage)
        same("manual", "manual", s.lastDef.get("redirect"))
        s.answer = (_, _, _) => s.reply(media, Seq(body), extra = Seq("url" -> "http://elsewhere.test/x"))
        same("final url", "binary_redirect_refused", code(bytes(h)))
        same("released", I(2), I(s.cancels.get))
      }

      add("H22: a progress callback that throws never changes a read") { s =>
        s.answer = (_, _, _) => s.reply(media, Seq(body))
        val (_, h) = handle(sclient(s), r)
        same("bytes", body, bytes(h, null, raising))
        same("info", I(200), info(h).get("status"))
      }

      add("H29: a coded answer is never digest-verified; identity listed twice is identity") { s =>
        val coded = B8("GZIPPED-BYTES")
        s.answer = (_, _, _) => s.reply(media, Seq(body), headers = Seq("content-encoding" -> "gzip",
          "repr-digest" -> sha("sha-256", coded), "content-digest" -> sha("sha-256", coded)))
        val (_, h) = handle(sclient(s, om("identity" -> B(false))), r)
        same("resolves", body, bytes(h))
        val d = Helpers.toMapAny(info(h).get("digest"))
        same("algorithm", "sha-256", d.get("algorithm"))
        same("unverified", B(false), d.get("verified"))
        same("coded", "coded", d.get("reason"))
        val (_, h2) = handle(sclient(s, om("identity" -> B(false), "digest" -> om("required" -> B(true)))), r)
        same("required", "binary_digest_required", code(bytes(h2)))
        for (enc <- Seq("identity, identity", " IDENTITY ,identity")) {
          s.answer = (_, _, _) => s.reply(media, Seq(body), headers = Seq("content-encoding" -> enc, "repr-digest" -> sha("sha-256", body)))
          val (_, h3) = handle(sclient(s), r)
          same("identity " + enc, body, bytes(h3))
          same("verified", B(has("digest")), prop(info(h3).get("digest"), "verified"))
          check(prop(info(h3).get("digest"), "reason") == null, "a reason")
        }
      }

      if (has("fs")) {
        add("H8 H9: a missing directory and a long name are refused before any request, naming no path") { s =>
          val dir = scratch()
          Files.write(dir.resolve("file.txt"), B8("x"))
          val (_, h) = handle(sclient(s), r)
          for ((path, msg) <- Seq((dir.resolve("no-such-SECRETDIR").resolve("x.bin"), "The destination's directory cannot be used (ENOENT)."),
              (dir.resolve("file.txt").resolve("x.bin"), "The destination's directory is not a directory."),
              (dir.resolve("n" * 300), "(ENAMETOOLONG)."))) {
            val before = s.calls.get
            val e = refused(call(h, "save", path.toString, null, null))
            same("code", "binary_path_refused", e.code)
            check(contains(e.getMessage, msg), e.getMessage)
            check(!contains(shown(e), dir.toString) && !contains(shown(e), "SECRETDIR"), shown(e))
            same("no request", I(before), I(s.calls.get))
          }
        }

        add("H9: a special file is never a destination, nor a source") { s =>
          val dir = scratch()
          fifo(dir, "pipe") match {
            case null => println("skip H9: no FIFO here")
            case path =>
              val sdk = sclient(s)
              val (_, h) = handle(sdk, r)
              same("destination", "binary_path_refused", code(call(h, "save", path.toString, om("overwrite" -> B(true)), null)))
              same("source", "binary_source_refused", code(sdk.binary.path(path.toString)))
              same("no request", I(0), I(s.calls.get))
          }
        }

        add("H10: a server name of 250 bytes saves whole; of 300, cut at a character") { s =>
          val long = "a" * 246 + ".bin"
          savedInto(s, r, "attachment; filename=\"" + long + "\"") match {
            case (Seq(name), null) => same("whole", long, name)
            case other => throw new AssertionError("250: " + other)
          }
          if (!"é".equals(new String("é".getBytes(StandardCharsets.UTF_8), java.nio.charset.Charset.defaultCharset())) ||
              !"UTF-8".equalsIgnoreCase(System.getProperty("sun.jnu.encoding", ""))) {
            println("skip H10 multi-byte: the JVM cannot form such a path in this locale")
          }
          else savedInto(s, r, "attachment; filename*=UTF-8''" + "%C3%A9" * 150) match {
            case (Seq(name), null) => same("cut", I(254), I(name.getBytes(StandardCharsets.UTF_8).length))
            case other => throw new AssertionError("300: " + other)
          }
        }

        for ((label, disposition, expected) <- Seq(
            ("H11", "attachment; filename=\".bashrc\"", "bashrc"),
            ("H11", "attachment; filename*=UTF-8''invoice%E2%80%AEtxt.exe", "invoicetxt.exe"),
            ("H11", "attachment; filename*=UTF-8''a%C2%85b%E2%80%A8c.wav", "abc.wav"),
            ("H11", "attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav"),
            ("H11", "attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%C3.wav", "plain.wav"),
            ("H11", "attachment; filename*=UTF-8''%E3%80%80", null),
            ("A11", "attachment; filename*=UTF-8''invoice%D8%9Ctxt.exe", "invoicetxt.exe"),
            ("A11", "attachment; filename*=UTF-8''pay%E2%80%8Bpal.exe", "paypal.exe"),
            ("A11", "attachment; filename*=UTF-8''%EF%BB%BFreport.pdf", "report.pdf"),
            ("A11", "attachment; filename*=UTF-8''%E2%80%8B", null),
            ("A11", "attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", "safe.txt; filename=UTF-8''evil.exe"),
            ("A11", "attachment; xfilename=\"chosen.exe\"", null),
            ("A11", "attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav"))) {
          add(label + ": " + disposition) { s =>
            savedInto(s, r, disposition) match {
              case (Seq(name), null) if expected != null => same("saved as", expected, name)
              case (Seq(), e) if expected == null && e != null => same("no name", "binary_path_refused", e.code)
              case other => throw new AssertionError("got " + other)
            }
          }
        }

        add("H12: a progress callback that throws is ignored; a body that breaks leaves no partial") { s =>
          val dir = scratch()
          s.answer = (_, _, _) => s.reply(media, Seq(B8("abc")), headers = Seq("content-length" -> "5000"), broken = "reset")
          val (_, h) = handle(sclient(s), r)
          same("code", "binary_truncated", code(call(h, "save", dir.resolve("x.bin").toString, null, raising)))
          same("empty", Seq(), listing(dir))
        }

        add("H22: a progress callback that throws never changes a save") { s =>
          val dir = scratch()
          s.answer = (_, _, _) => s.reply(media, Seq(body))
          val (ent, h) = handle(sclient(s), r)
          check(call(h, "save", dir.resolve("x.bin").toString, null, raising) eq ent, "not the entity")
          same("file", body, Files.readAllBytes(dir.resolve("x.bin")))
          same("one request", I(1), I(s.calls.get))
        }

        add("H14: a cancel from another thread interrupts a stalled save, and leaves nothing") { s =>
          val dir = scratch()
          val stalled = new CountDownLatch(1)
          val signal = new java.util.concurrent.CompletableFuture[Object]()
          s.answer = (_, _, _) => {
            val hs = om("content-type" -> media, "content-length" -> "5000")
            val in = new InputStream {
              private var n = 0
              override def read(): Int = throw new java.io.IOException("one byte")
              override def read(buf: Array[Byte], off: Int, len: Int): Int = {
                n += 1
                if (1 < n) { stalled.countDown(); Thread.sleep(20000) }
                buf(off) = 'c'
                1
              }
              override def close(): Unit = s.cancels.incrementAndGet()
            }
            om("status" -> I(200), "statusText" -> "OK", "headers" -> hs, "stream" -> in)
          }
          val t = new Thread(() => { stalled.await(); Thread.sleep(50); signal.complete("stop"); () })
          t.setDaemon(true)
          t.start()
          val (_, h) = handle(sclient(s), r)
          val t0 = System.nanoTime()
          same("code", "request_aborted", code(call(h, "save", dir.resolve("x.bin").toString, null, om("signal" -> signal))))
          check((System.nanoTime() - t0) / 1000000L < 3000, "not prompt")
          check(1 <= s.cancels.get, "the body was not closed")
          same("empty", Seq(), listing(dir))
        }

        add("H27: a name the server gives never replaces a file, whatever overwrite says") { s =>
          val dir = scratch()
          Files.write(dir.resolve("take.bin"), B8("mine"))
          s.answer = (_, _, _) => s.reply(media, Seq(body), headers = Seq("content-disposition" -> "attachment; filename=\"take.bin\""))
          val (_, h) = handle(sclient(s), r)
          val e = refused(call(h, "saveInto", dir.toString, om("overwrite" -> B(true)), null))
          same("code", "binary_exists", e.code)
          check(contains(e.getMessage, "a name the server gives never replaces a file"), e.getMessage)
          same("kept", "mine", new String(Files.readAllBytes(dir.resolve("take.bin")), StandardCharsets.UTF_8))
          same("nothing else", Seq("take.bin"), listing(dir))
          s.answer = (_, _, _) => s.reply(media, Seq(body))
          call(h, "saveInto", dir.toString, om("overwrite" -> B(true), "name" -> "take.bin"), null)
          same("the caller's own name", body, Files.readAllBytes(dir.resolve("take.bin")))
        }
      }
    }

    w.foreach { w =>
      val content = Array.tabulate[Byte](3000)(i => (i * 3).toByte)
      def readsBody(s: Script): (Int, String, JMap[String, Object]) => Object = (_, _, d) => { drain(d.get("body")); s.record() }

      if (has("stream")) {
        add("H19: a slow transport holds the upload back") { s =>
          var handed = 0
          var most = 0
          s.answer = (_, _, d) => {
            d.get("body") match {
              case in: InputStream =>
                var k = 0
                val buf = new Array[Byte](300)
                while (0 <= in.read(buf)) { k += 1; most = Math.max(most, handed - k) }
              case _ =>
            }
            s.record()
          }
          val sdk = sclient(s)
          val src = sdk.binary.stream(Iterator.fill(10)({ handed += 1; Array.fill[Byte](300)('u') }))
          call(handle(sdk, w)._2, "put", src, null, null)
          same("ahead by", I(0), I(most))
          same("all given", I(10), I(handed))
        }

        add("a stream source declaring more bytes than it yields, or fewer, is refused") { s =>
          s.answer = readsBody(s)
          val sdk = sclient(s)
          val (_, h) = handle(sdk, w)
          val e = refused(call(h, "put", sdk.binary.stream(Iterator(B8("abc"), B8("de")), 10L), null, null))
          same("code", "binary_source_refused", e.code)
          check(contains(e.getMessage, "A stream source gave 5 of the 10 bytes it declared."), e.getMessage)
          val e2 = refused(call(h, "put", sdk.binary.stream(Iterator(B8("abc"), B8("de")), 3L), null, null))
          check(contains(e2.getMessage, "A stream source gave more than the 3 bytes it declared."), e2.getMessage)
        }

        add("a stream that declares no bytes and gives some sends nothing") { s =>
          s.answer = readsBody(s)
          val sdk = sclient(s)
          val (_, h) = handle(sdk, w)
          val e = refused(call(h, "put", sdk.binary.stream(Iterator(B8("abc")), 0L), null, null))
          same("code", "binary_source_refused", e.code)
          same("requests", I(0), I(s.calls.get))
        }

        add("a call given up on as its stream stalls ends at once") { s =>
          s.answer = readsBody(s)
          val sdk = sclient(s)
          endsAtOnce((in, signal) => call(handle(sdk, w)._2, "put", sdk.binary.stream(in, 0L), null, signal))
          endsAtOnce((in, signal) => call(handle(sdk, w)._2, "put", in, null, signal))
        }

        add("a stream longer than it declares gives no request the whole of that length") { s =>
          var got = 0
          s.answer = (_, _, d) => {
            d.get("body") match {
              case in: InputStream =>
                val buf = new Array[Byte](8)
                var n = in.read(buf)
                while (0 <= n) { got += n; n = in.read(buf) }
              case _ =>
            }
            s.record()
          }
          val sdk = sclient(s)
          val (_, h) = handle(sdk, w)
          val e = refused(call(h, "put", sdk.binary.stream(Iterator(B8("abc"), B8("de")), 3L), null, null))
          same("code", "binary_source_refused", e.code)
          check(got < 3, got + " of the 3 bytes went")
        }

        add("a source that fills one buffer again for each piece has every piece sent as it was given") { s =>
          def refill: Iterator[Array[Byte]] = new Iterator[Array[Byte]] {
            private val piece = new Array[Byte](1000)
            private var filled = 0
            def hasNext: Boolean = { if (3 == filled) java.util.Arrays.fill(piece, 0: Byte); filled < 3 }
            def next(): Array[Byte] = { filled += 1; java.util.Arrays.fill(piece, filled.toByte); piece }
          }
          for (size <- Seq(3000L, -1L)) {
            var got = Array.emptyByteArray
            s.answer = (_, _, d) => { got = drain(d.get("body")); s.record() }
            val sdk = sclient(s)
            call(handle(sdk, w)._2, "put", sdk.binary.stream(refill, size), null, null)
            check(java.util.Arrays.equals(Array.tabulate(3000)(at => (1 + at / 1000).toByte), got), "size " + size)
          }
        }

        add("H15: an upload answered early releases its stream source") { s =>
          s.answer = (_, _, d) => {
            d.get("body") match { case in: InputStream => in.read(new Array[Byte](5)); case _ => }
            val json: Supplier[Object] = () => null
            om("status" -> I(412), "statusText" -> "Precondition Failed", "headers" -> om("content-type" -> "application/json"),
              "json" -> json, "body" -> "{}")
          }
          val sdk = sclient(s)
          val closed = new java.util.concurrent.atomic.AtomicInteger()
          val caller = new ByteArrayInputStream(Array.fill[Byte](200000)('c')) {
            override def close(): Unit = closed.incrementAndGet()
          }
          refused(call(handle(sdk, w)._2, "put", sdk.binary.stream(caller), null, null))
          same("closed", I(1), I(closed.get))
        }

        add("a read that lands after its call has ended is not reported") { s =>
          val asked = new CountDownLatch(1)
          val land = new CountDownLatch(1)
          val landed = new CountDownLatch(1)
          val held = new InputStream {
            private var reads = 0
            override def read(): Int = throw new UnsupportedOperationException()
            override def read(buf: Array[Byte], off: Int, len: Int): Int = {
              reads += 1
              if (2 == reads) {
                asked.countDown()
                land.await(30, TimeUnit.SECONDS)
              }
              math.min(len, 1024)
            }
          }
          s.answer = (_, _, d) => {
            val body = d.get("body").asInstanceOf[InputStream]
            val reading = new Thread(new Runnable {
              def run(): Unit =
                try body.readNBytes(2048)
                catch { case _: java.io.IOException => }
                finally landed.countDown()
            })
            reading.setDaemon(true)
            reading.start()
            asked.await(30, TimeUnit.SECONDS)
            val json: Supplier[Object] = () => null
            om("status" -> I(413), "statusText" -> "Content Too Large", "headers" -> om("content-type" -> "application/json"),
              "json" -> json, "body" -> "{}")
          }
          val sdk = sclient(s)
          val reports = new java.util.concurrent.atomic.AtomicInteger()
          val e = refused(call(handle(sdk, w)._2, "put", sdk.binary.stream(held), null,
            om("progress" -> ((_: JMap[String, Object]) => { reports.incrementAndGet(); () }))))
          same("status", I(413), I(e.status))
          val during = reports.get
          // Reports come at most ten a second.
          Thread.sleep(150)
          land.countDown()
          landed.await(30, TimeUnit.SECONDS)
          same("reports", "1, 1", "" + during + ", " + reports.get)
        }

        add("H8: a caller's stream that fails is reported by what failed, never its text") { s =>
          s.answer = readsBody(s)
          val sdk = sclient(s)
          val broken = new InputStream {
            override def read(): Int = throw new java.io.IOException("SOURCE-SECRET text")
          }
          val e = refused(call(handle(sdk, w)._2, "put", sdk.binary.stream(broken), null, null))
          same("code", "binary_source_refused", e.code)
          check(contains(e.getMessage, "The stream source failed while it was sent (IOException)."), e.getMessage)
          check(!contains(shown(e), "SOURCE-SECRET"), shown(e))
        }
      }

      if (has("fs")) {
        add("H8: a path source removed after it was made fails naming no path") { s =>
          val dir = scratch()
          val path = dir.resolve("secret-source.bin")
          Files.write(path, B8("content"))
          s.answer = readsBody(s)
          val sdk = sclient(s)
          val src = sdk.binary.path(path.toString)
          Files.delete(path)
          val e = refused(call(handle(sdk, w)._2, "put", src, null, null))
          same("code", "binary_source_refused", e.code)
          check(contains(e.getMessage, "cannot be opened (ENOENT)."), e.getMessage)
          check(!contains(shown(e), "secret-source") && !contains(shown(e), dir.toString), shown(e))
        }

        add("H37: a path source replaced by a FIFO or another file is refused, without blocking") { s =>
          val dir = scratch()
          val path = dir.resolve("src.bin")
          Files.write(path, content)
          s.answer = readsBody(s)
          val sdk = sclient(s)
          val (_, h) = handle(sdk, w)
          val src = sdk.binary.path(path.toString)
          val other = dir.resolve("other.bin")
          Files.write(other, Array.fill[Byte](content.length)('o'))
          Files.move(other, path, java.nio.file.StandardCopyOption.REPLACE_EXISTING)
          val e = refused(call(h, "put", src, null, null))
          check(contains(e.getMessage, "is no longer the file it named"), e.getMessage)
          val src2 = sdk.binary.path(path.toString)
          Files.delete(path)
          fifo(dir, "src.bin") match {
            case null => println("skip H37 FIFO: no FIFO here")
            case _ =>
              val e2 = refused(call(h, "put", src2, null, null))
              check(contains(e2.getMessage, "is no longer the file it named"), e2.getMessage)
          }
        }

        add("an empty file that has grown when it is sent again is refused") { s =>
          val path = scratch().resolve("late.bin")
          Files.write(path, B8(""))
          s.answer = (_, _, _) => {
            Files.write(path, B8("late"))
            om("status" -> I(307), "statusText" -> "X", "headers" -> om("location" -> "/moved"))
          }
          val sdk = sclient(s)
          val e = refused(call(handle(sdk, w)._2, "put", sdk.binary.path(path.toString), null, null))
          same("code", "binary_source_refused", e.code)
          same("requests", I(1), I(s.calls.get))
        }
      }

      add("H22 B10: a progress callback that throws never changes a put; info() has the bytes sent") { s =>
        s.answer = readsBody(s)
        val sdk = sclient(s)
        val (ent, h) = handle(sdk, w)
        check(call(h, "put", sdk.binary.bytes(content), null, raising) eq ent, "not the entity")
        same("size", I(content.length), info(h).get("size"))
      }

      add("B10: a put the store answers counts the bytes sent") { s =>
        val id = params(w.point).values().toArray.headOption.map(String.valueOf).getOrElse("p1")
        val sdk = ProjectNameSDK.testSDK(om("entity" -> om(w.entity -> om(id -> merge(om("id" -> id), params(w.point))))),
          SdkTestSupport.atPath(om("feature" -> om("binary" -> om("active" -> B(true))))))
        val (_, h) = handle(sdk, w)
        call(h, "put", sdk.binary.bytes(content), null, null)
        same("size", I(content.length), info(h).get("size"))
      }
    }

    m.foreach { m =>
      add("H21: a multipart create answered 302 is refused; a 303 is followed") { s =>
        val field = listOf(prop(m.point, "body").asInstanceOf[JMap[String, Object]].get("fields"))
          .find(f => java.lang.Boolean.TRUE == prop(f, "binary")).map(f => String.valueOf(prop(f, "name"))).getOrElse("")
        def send(): Any = {
          val sdk = sclient(s)
          val ent = entity(sdk, m.entity)
          call(ent, m.op, merge(params(m.point), select(m.slot), om(field -> sdk.binary.bytes(B8("PART-CONTENT"), "part.bin"))), null)
        }
        s.answer = (n, _, d) => { drain(d.get("body")); if (1 == n) s.reply(null, Nil, status = 302, headers = Seq("location" -> "/moved")) else s.record() }
        val method = try { send(); null } catch { case e: SdkError => e }
        val first = String.valueOf(s.defs.synchronized(s.defs.get(0))._2.get("method"))
        if ("POST" == first) {
          check(method != null, "the 302 was followed")
          same("code", "binary_redirect_refused", method.code)
          check(contains(method.getMessage, "it would send the request again without its file"), method.getMessage)
          same("one request", I(1), I(s.calls.get))
        }
        s.calls.set(0)
        s.defs.synchronized(s.defs.clear())
        s.answer = (n, _, d) => { drain(d.get("body")); if (1 == n) s.reply(null, Nil, status = 303, headers = Seq("location" -> "/moved")) else s.record() }
        send()
        same("followed", I(2), I(s.calls.get))
        same("as a GET", "GET", s.defs.synchronized(s.defs.get(1))._2.get("method"))
      }
    }
    out.toSeq
  }

  // Runs a case over a raw listener, which answers each connection on a thread of its own.
  private def rawBase(answer: Socket => Unit)(run: String => Unit): Unit = {
    val server = new ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    def started(body: Runnable): Unit = {
      val thread = new Thread(body)
      thread.setDaemon(true)
      thread.start()
    }
    started(() =>
      try while (true) {
        val socket = server.accept()
        // A case may end before its answer does: the client went first.
        started(() => try answer(socket) catch { case _: Exception => } finally socket.close())
      }
      catch { case _: java.io.IOException => })
    try run("http://127.0.0.1:" + server.getLocalPort)
    finally server.close()
  }

  private def headOf(socket: Socket): String = {
    val in = socket.getInputStream
    val head = new StringBuilder
    while (!head.endsWith("\r\n\r\n")) {
      val c = in.read()
      if (c < 0) throw new java.io.EOFException()
      head.append(c.toChar)
    }
    head.toString
  }

  private def answers(socket: Socket, status: String, headers: Seq[(String, String)], body: Array[Byte]): Unit = {
    val lines = headers.map { case (k, v) => k + ": " + v + "\r\n" }.mkString
    socket.getOutputStream.write(("HTTP/1.1 " + status + "\r\n" + lines + "\r\n").getBytes(Latin1) ++ body)
    socket.getOutputStream.flush()
  }

  // Answers an upload without reading it, and closes: 200 below /done, else 413.
  private def unread(socket: Socket): Unit = {
    val status = if (headOf(socket).contains(" /done/")) "200 OK" else "413 Content Too Large"
    answers(socket, status, Seq("content-type" -> "application/json", "content-length" -> "2"), B8("{}"))
    socket.shutdownOutput()
    Thread.sleep(300)
  }

  // Takes each request whole, and answers those below /late/ after two seconds.
  private def slow(sent: JMap[String, String])(socket: Socket): Unit = {
    val head = headOf(socket)
    val length = "(?i)\r\ncontent-length: *(\\d+)".r.findFirstMatchIn(head).map(_.group(1).toInt).getOrElse(0)
    val body = socket.getInputStream.readNBytes(length)
    " /late/(\\w+)".r.findFirstMatchIn(head) match {
      case None => mute(socket)
      case Some(late) =>
        sent.put(late.group(1), sha("sha-256", body))
        Thread.sleep(2000)
        answers(socket, "200 OK", Seq("content-type" -> "application/json", "connection" -> "close",
          "content-length" -> "2"), B8("{}"))
    }
  }

  // Reads what comes, and never says a word.
  private def mute(socket: Socket): Unit = socket.getInputStream.transferTo(OutputStream.nullOutputStream())

  // Runs a transfer that is to end by this limit of its own.
  private def lapses(kind: String, ms: Int)(run: => Any): Unit = {
    val e = refused(run)
    same("code", "timeout", e.code)
    same("timeout", kind + " " + ms, String.valueOf(prop(e.timeout, "kind")) + " " + prop(e.timeout, "ms"))
  }

  // `own` takes a file of any size at its own endpoint, by no link.
  private def transportCases(r: Option[Slot], w: Option[Slot], m: Option[Slot],
      own: Option[Slot]): Seq[(String, Script => Unit)] = {
    val out = scala.collection.mutable.ArrayBuffer[(String, Script => Unit)]()
    def add(name: String)(run: Script => Unit): Unit = out += ((name, run))

    r.foreach { r =>
      val media = mediaOf(r)

      // A raw listener: a declared length, part of the body, then the socket
      // closed, whatever the reader is doing.
      def cutListener(): java.net.ServerSocket = {
        val server = new java.net.ServerSocket(0, 50, java.net.InetAddress.getLoopbackAddress)
        val t = new Thread(() => {
          try while (!server.isClosed) {
            val sock = server.accept()
            try {
              headOf(sock)
              val o = sock.getOutputStream
              o.write(("HTTP/1.1 200 OK\r\ncontent-type: " + media + "\r\ncontent-length: 1048576\r\n" +
                "etag: \"cut\"\r\naccept-ranges: bytes\r\nconnection: close\r\n\r\n").getBytes(StandardCharsets.US_ASCII))
              o.write(Array.fill[Byte](200000)('k'))
              o.flush()
            }
            catch { case _: Exception => }
            finally sock.close()
          }
          catch { case _: Exception => }
        })
        t.setDaemon(true)
        t.start()
        server
      }

      if (has("stream")) add("H23: a body closed early under a slow reader fails the call, not the process") { s =>
        val server = cutListener()
        val uncaught = new java.util.concurrent.atomic.AtomicReference[Throwable]()
        val before = Thread.getDefaultUncaughtExceptionHandler
        Thread.setDefaultUncaughtExceptionHandler((_, e) => uncaught.set(e))
        try {
          val (_, h) = handle(client("http://127.0.0.1:" + server.getLocalPort), r)
          var got = 0L
          val e = refused(call(h, "pipe", ((c: Array[Byte]) => { got += c.length; Thread.sleep(15) }), null, null))
          same("code", "binary_truncated", e.code)
          check(got < 1048576, "all declared bytes taken")
          check(uncaught.get == null, "uncaught: " + uncaught.get)
        }
        finally { Thread.setDefaultUncaughtExceptionHandler(before); server.close() }
      }

      if (has("fs")) add("H23: a body closed early fails a save and leaves nothing behind") { s =>
        val server = cutListener()
        try {
          val dir = scratch()
          val (_, h) = handle(client("http://127.0.0.1:" + server.getLocalPort), r)
          same("code", "binary_truncated", code(call(h, "save", dir.resolve("x.bin").toString, null, null)))
          same("empty", Seq(), listing(dir))
        }
        finally server.close()
      }

      // A raw listener that closes the first answer early and honours a
      // range after it. Each connection is served on the accepting thread,
      // one at a time, so no case's plan can reach another's request.
      val WHOLE = Array.tabulate[Byte](300000)(i => ((i * 13 + 5) & 255).toByte)
      val CUT = 100000
      def earlyListener(asked: java.util.List[String]): java.net.ServerSocket = {
        val server = new java.net.ServerSocket(0, 50, java.net.InetAddress.getLoopbackAddress)
        val t = new Thread(() => {
          try while (!server.isClosed) {
            val sock = server.accept()
            try {
              val range = "(?im)^range:\\s*bytes=(\\d+)-".r.findFirstMatchIn(headOf(sock)).map(_.group(1)).getOrElse("")
              asked.add(range)
              val start = if (range.isEmpty) 0 else range.toInt
              val o = sock.getOutputStream
              val status = if (range.isEmpty) "200 OK" else "206 Partial Content"
              o.write(("HTTP/1.1 " + status + "\r\ncontent-type: " + media + "\r\ncontent-length: " + (WHOLE.length - start) +
                "\r\netag: \"e1\"\r\naccept-ranges: bytes\r\n" +
                (if (range.isEmpty) "" else "content-range: bytes " + start + "-" + (WHOLE.length - 1) + "/" + WHOLE.length + "\r\n") +
                "connection: close\r\n\r\n").getBytes(StandardCharsets.US_ASCII))
              o.write(WHOLE, start, if (range.isEmpty) CUT else WHOLE.length - start)
              o.flush()
            }
            catch { case _: Exception => }
            finally sock.close()
          }
          catch { case _: Exception => }
        })
        t.setDaemon(true)
        t.start()
        server
      }

      if (has("fs") && has("resume")) add("H23: a body closed early is asked again from where it stopped, and completes") { s =>
        val asked = java.util.Collections.synchronizedList(new ArrayList[String]())
        val server = earlyListener(asked)
        try {
          val file = scratch().resolve("resumed.bin")
          val (_, h) = handle(client("http://127.0.0.1:" + server.getLocalPort), r)
          call(h, "save", file.toString, null, null)
          same("requests", I(2), I(asked.size))
          same("first", "", asked.get(0))
          check(0 < asked.get(1).toInt && asked.get(1).toInt <= CUT, String.valueOf(asked))
          same("file", sha("sha-256", WHOLE), sha("sha-256", Files.readAllBytes(file)))
        }
        finally server.close()
      }

      if (featured("netsim")) add("H38: a simulated body fault touches a transfer and nothing else") { s =>
        val file = Array.tabulate[Byte](1000)(i => i.toByte)
        s.answer = (_, url, _) => if (url.endsWith("/json")) {
          val json: Supplier[Object] = () => SCALAPACKAGE.utility.Json.parse("{\"name\":\"whole\"}")
          om("status" -> I(200), "statusText" -> "OK", "headers" -> om("content-type" -> "application/json"),
            "json" -> json, "body" -> "{\"name\":\"whole\"}")
        } else s.reply(media, Seq(file))
        val sdk = new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> "http://api.test", "auth" -> om("active" -> B(false)),
          "system" -> om("fetch" -> s.fetch), "feature" -> om("binary" -> om("active" -> B(true)), "netsim" -> om("active" -> B(true),
            "body" -> om("cut" -> om("after" -> I(10)), "corrupt" -> om("at" -> I(2))))))))
        val res = sdk.direct(om("path" -> "json"))
        same("ok", B(true), res.get("ok"))
        same("data", "whole", prop(res.get("data"), "name"))
        val (_, h) = handle(sdk, r)
        same("cut", "binary_truncated", code(bytes(h)))
        same("whole", file, bytes(h))
      }

      add("H28: a suffix range is answered whole, or refused") { s =>
        val ask = om("range" -> om("last" -> I(100)))
        def answer(cr: String, n: Int): Unit =
          s.answer = (_, _, _) => s.reply(media, Seq(Array.fill[Byte](n)('s')), status = 206, headers = Seq("content-range" -> cr))
        val (_, h) = handle(sclient(s), r)
        answer("bytes 998-999/1000", 2)
        same("a part of the suffix", "binary_truncated", code(bytes(h, ask)))
        answer("bytes 0-69/70", 70)
        same("a shorter file whole", I(70), I(bytes(h, ask).length))
        answer("bytes 900-999/1000", 100)
        same("the suffix", I(100), I(bytes(h, ask).length))
      }

      // The listener sends at once; each reader waits once, half as long
      // again as the idle limit, and the limit must not fire. The readers run
      // side by side.
      add("H30: the idle limit times the network, not a reader that waits") { s =>
        val server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0)
        val workers = Executors.newCachedThreadPool()
        server.setExecutor(workers)
        server.createContext("/", (ex: HttpExchange) => {
          try {
            ex.getRequestBody.readAllBytes()
            ex.getResponseHeaders.set("Content-Type", media)
            ex.sendResponseHeaders(200, 200000)
            ex.getResponseBody.write(Array.fill[Byte](200000)('i'))
          }
          catch { case _: Exception => }
          finally ex.close()
        })
        server.start()
        try {
          val base = "http://127.0.0.1:" + server.getAddress.getPort
          def fresh(): Object = handle(client(base, om("idle" -> I(1000))), r)._2
          val wait = 1500L
          if (has("stream")) {
            together(() => {
              val in = call(fresh(), "stream", null, null).asInstanceOf[InputStream]
              val buf = new Array[Byte](65536)
              var n = 0L
              var k = in.read(buf)
              while (0 <= k) { if (0 == n) Thread.sleep(wait); n += k; k = in.read(buf) }
              same("stream", I(200000), I(n.toInt))
            }, () => {
              var p = 0L
              call(fresh(), "pipe", ((c: Array[Byte]) => { if (0 == p) Thread.sleep(wait); p += c.length }), null, null)
              same("pipe", I(200000), I(p.toInt))
            }, () => {
              val late = call(fresh(), "stream", null, null).asInstanceOf[InputStream]
              Thread.sleep(wait)
              same("unread, then read", I(200000), I(readAll(late).length))
            })
          }
          else same("bytes", I(200000), I(bytes(fresh()).length))
        }
        finally { server.stop(0); workers.shutdownNow() }
      }

      add("a transfer past a limit of its own says which in its error's timeout") { _ =>
        rawBase { socket =>
          headOf(socket)
          answers(socket, "200 OK", Seq("content-type" -> media, "content-length" -> "1000"), B8("0123456789"))
          mute(socket)
        } { base => lapses("idle", 150)(bytes(handle(client(base, om("idle" -> I(150))), r)._2)) }
      }

      add("coded refusal: an error answer keeps its status, compressed or without an end") { _ =>
        val random = new java.util.Random(7)
        val said = "refused: " + Seq.fill(150000)(('a' + random.nextInt(26)).toChar).mkString
        val whole = packed(B8(said))
        check(65536 < whole.length, "packed to " + whole.length)
        val start = said.substring(0, 65536)
        for ((body, coded, seen) <- Seq((whole, true, start), (B8("plain text"), true, ""), (B8(start), false, start))) {
          val headers = if (!coded) Nil
            else Seq("content-encoding" -> "gzip", "content-length" -> body.length.toString, "connection" -> "close")
          rawBase { socket =>
            headOf(socket)
            answers(socket, "503 Service Unavailable", ("content-type" -> "text/plain") +: headers, body)
            mute(socket)
          } { base =>
            val sdk = client(base, om("idle" -> I(2000)))
            val e = refused(bytes(handle(sdk, r)._2))
            same("status", I(503), I(e.status))
            same("code", "request_status", e.code)
            val ctx = sdk.getUtility().makeContext(om("opname" -> "load"), sdk.getRootCtx())
            ctx.point = new LinkedHashMap[String, Object](r.point)
            val res = ctx.utility.fetcher(ctx, base + "/file", om("method" -> "GET"))
            same("preview", seen, ResultBody.boundedText(new Response(Helpers.toMapAny(res)), 65536))
          }
        }
      }

      add("a refusal keeps its status and a redirect is followed, whatever becomes of their text") { s =>
        val why = B8("{\"why\":\"held\"}")
        val held = om("why" -> "held")
        def typed(media: String, more: (String, String)*): Seq[(String, String)] =
          Seq("content-type" -> media, "connection" -> "close") ++ more
        def json(more: (String, String)*): Seq[(String, String)] = typed("application/json", more*)
        def coded(text: Array[Byte]): (String, Seq[(String, String)], Array[Byte]) =
          ("403 Forbidden", json("content-encoding" -> "gzip", "content-length" -> text.length.toString), text)
        // Each answer goes at once; what states no length has no end either.
        val says = Map(
          "open" -> ("403 Forbidden", json(), why),
          "part" -> ("403 Forbidden", json(), why.take(9)),
          "cut" -> ("403 Forbidden", json("content-length" -> "99"), why),
          "coded" -> coded(packed(why)),
          "false" -> coded(why),
          "moved" -> ("302 Found", json("location" -> "/file"), why),
          "file" -> ("200 OK", typed(media, "content-length" -> "4"), B8("FILE")))
        // Reads what is refused with 403, and gives the body that the error holds.
        def turned(sdk: ProjectNameSDK, ctrl: JMap[String, Object] = null): Object = {
          val e = refused(bytes(handle(sdk, r)._2, null, ctrl))
          same("code", "request_status", e.code)
          same("status", I(403), I(e.status))
          prop(e.result, "body")
        }

        rawBase { socket =>
          val kind = headOf(socket).split("[ /]+")(1)
          val (status, headers, body) = says(kind)
          answers(socket, status, headers, body)
          if ("cut" != kind) mute(socket)
        } { base =>
          def at(kind: String, ms: Int): ProjectNameSDK =
            client(base + "/" + kind, om("connect" -> I(ms), "idle" -> I(ms)))
          for (kind <- Seq("open", "cut", "coded", "part", "false"))
            same(kind, if (Seq("part", "false").contains(kind)) null else held, turned(at(kind, 1000)))

          // The caller gives up once the status has come.
          val signal = new java.util.concurrent.CompletableFuture[Object]()
          turned(FarSite.hooked(at("open", 20000)) {
            (stage, _) => if ("PreResponse" == stage) signal.complete("stop")
          }, om("signal" -> signal))

          val began = System.nanoTime()
          same("followed", B8("FILE"), bytes(handle(at("moved", 20000), r)._2))
          check(System.nanoTime() - began < 10000000000L, "it waited for the redirect's text")
        }
        s.answer = (_, _, _) => s.reply("application/json", Seq(why), 403, broken = "cut")
        same("a supplied fetch", held, turned(sclient(s)))
      }

      add("a file that is not ready is asked for again by the same request, and no cache keeps that answer") { _ =>
        val file = B8("FILE-CONTENT")
        for (on <- Seq(Nil, Seq("cache")) if on.forall(featured)) {
          val asked = scala.collection.mutable.ArrayBuffer[Object]()
          val s = new Script()
          s.answer = (n, url, d) => {
            asked += Seq(url, d.get("method"), new LinkedHashMap[String, Object](Helpers.toMapAny(d.get("headers"))))
            if (n > 2) s.reply(mediaOf(r), Seq(file))
            else s.reply("application/json", Seq(B8("{}")), 202, Seq("retry-after" -> "0"))
          }
          val features = om(on.map(name => name -> om("active" -> B(true)))*)
          same("bytes", file, bytes(handle(sclient(s, sdkopts = om("feature" -> features)), r)._2))
          same("requests", (3, 1), (asked.size, asked.distinct.size))
        }
      }

      add("a call given up on while its transport or its answer stalls ends at once") { s =>
        endsAtOnce((in, signal) => {
          s.answer = (_, _, _) => { in.read(); s.record() }
          bytes(handle(sclient(s), r)._2, null, signal)
        })
        endsAtOnce((in, signal) => {
          s.answer = (_, _, _) => merge(s.reply(media, Nil), om("stream" -> in))
          bytes(handle(sclient(s), r)._2, null, signal)
        })
      }

      add("A11: a redirect's body is released, followed or refused") { s =>
        var moved: JMap[String, Object] = null
        s.answer = (n, _, _) => if (1 == n) { moved = s.reply(media, Seq(B8("moved")), status = 302, headers = Seq("location" -> "/moved")); moved }
          else s.reply(media, Seq(B8("here")))
        val (_, h) = handle(sclient(s), r)
        same("followed", B8("here"), bytes(h))
        check(moved.get("stream").asInstanceOf[Chunked].isClosed, "the redirect's body was not released")
        s.cancels.set(0)
        s.answer = (_, _, _) => s.reply(media, Seq(B8("moved")), status = 302, headers = Seq("location" -> "ftp://elsewhere.test/x"))
        same("refused", "binary_redirect_refused", code(bytes(h)))
        same("released when refused", I(1), I(s.cancels.get))
      }
    }

    def filed(label: String)(send: (ProjectNameSDK, Object) => Any): Unit = add(label) { s =>
      def source(sdk: ProjectNameSDK): Object =
        if (has("fs")) {
          val path = scratch().resolve("file.bin")
          Files.write(path, B8("FILE-CONTENT"))
          sdk.binary.path(path.toString)
        }
        else sdk.binary.bytes(B8("FILE-CONTENT"))
      for (status <- Seq(307, 308)) {
        s.calls.set(0)
        val bodies = new ArrayList[String]()
        s.answer = (n, _, d) => {
          bodies.add(new String(drain(d.get("body")), StandardCharsets.ISO_8859_1))
          if (1 == n) s.reply(null, Nil, status = status, headers = Seq("location" -> "/moved")) else s.record()
        }
        val sdk = sclient(s)
        send(sdk, source(sdk))
        same("followed " + status, I(2), I(s.calls.get))
        check(bodies.get(0) == bodies.get(1) && bodies.get(1).contains("FILE-CONTENT"), "the whole body again: " + bodies)
      }
      for ((headers, why) <- Seq((Seq("location" -> "https://elsewhere.test/moved"), "an upload never follows a redirect to another origin"),
          (Seq[(String, String)](), "it names no location"))) {
        s.calls.set(0)
        s.answer = (_, _, d) => { drain(d.get("body")); s.reply(null, Nil, status = 307, headers = headers) }
        val sdk = sclient(s)
        val e = refused(send(sdk, source(sdk)))
        same("code", "binary_redirect_refused", e.code)
        check(contains(e.getMessage, why), e.getMessage)
        same("one request", I(1), I(s.calls.get))
      }
    }

    m.foreach { m =>
      val field = listOf(prop(m.point, "body").asInstanceOf[JMap[String, Object]].get("fields"))
        .find(f => java.lang.Boolean.TRUE == prop(f, "binary")).map(f => String.valueOf(prop(f, "name"))).getOrElse("")
      filed("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails") { (sdk, src) =>
        call(entity(sdk, m.entity), m.op, merge(params(m.point), select(m.slot), om(field -> src)), null)
      }
    }
    w.foreach { w =>
      filed("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails") { (sdk, src) =>
        call(entity(sdk, w.entity), w.op, merge(params(w.point), select(w.slot), om("$body" -> src)), null)
      }
    }
    own.foreach { w =>
      def put(sdk: ProjectNameSDK, source: Object, ctrl: JMap[String, Object] = null): Unit =
        call(handle(sdk, w)._2, "put", source, null, ctrl)

      add("an upload answered before it was read whole ends with that answer") { _ =>
        // More than the sockets take at once.
        val large = new Array[Byte](1 << 24)
        def source(sdk: ProjectNameSDK, form: String): Object = form match {
          case "bytes" => large
          case "sized" => sdk.binary.stream(new ByteArrayInputStream(large), large.length.toLong)
          case _ => sdk.binary.stream(new ByteArrayInputStream(large))
        }
        val forms = if (has("stream")) Seq("bytes", "sized", "unsized") else Seq("bytes")
        rawBase(unread) { base =>
          for (status <- Seq(413, 200); form <- forms) {
            val sdk = client(base + (if (200 == status) "/done" else ""))
            val got = try { put(sdk, source(sdk, form)); 200 } catch { case e: SdkError => e.status }
            // Elsewhere than on Linux a reset can take the answer with it before it is read.
            check(status == got || (-1 == got && !System.getProperty("os.name").startsWith("Linux")),
              form + " " + status + ": " + got)
          }
        }
      }

      add("an upload from memory runs on past the connect limit while it moves") { _ =>
        val sent = new java.util.concurrent.ConcurrentHashMap[String, String]()
        val large = Array.tabulate[Byte](200000)(i => ((i * 13 + 5) & 255).toByte)
        val text = "line\n" * 40000
        rawBase(slow(sent)) { base =>
          together(Seq[(String, Object, Array[Byte])](("bytes", large, large), ("text", text, B8(text))).map {
            case (form, source, whole) => () => {
              put(client(base + "/late/" + form, om("connect" -> I(1000), "idle" -> I(20000))), source)
              same(form, sha("sha-256", whole), sent.get(form))
              val never = client(base + "/never", om("connect" -> I(20000), "idle" -> I(300)))
              lapses("idle", 300)(put(never, source))
            }
          }*)
        }
      }

      add("an upload from memory ends with its caller's signal") { _ =>
        val large = new Array[Byte](1 << 24)
        val signal = new java.util.concurrent.CompletableFuture[Object]()
        val took = new java.util.concurrent.CompletableFuture[Object]()
        // Reads bit by bit, and has the call given up on by the first of them.
        def slowly(socket: Socket): Unit = {
          val buf = new Array[Byte](1 << 16)
          var all = 0
          try Iterator.continually(socket.getInputStream.read(buf)).takeWhile(0 < _).foreach { n =>
            all += n
            signal.complete(null)
            Thread.sleep(10)
          }
          finally took.complete(I(all))
        }
        rawBase(slowly) { base =>
          val sdk = client(base, om("connect" -> I(20000), "idle" -> I(20000)))
          same("the call", "request_aborted", code(put(sdk, large, om("signal" -> signal))))
          val all = num(took.get(20, TimeUnit.SECONDS))
          check(all < large.length, all + " bytes arrived")
        }
      }

      add("a connection that is never made ends at the connect limit") { _ =>
        val file = B8("FILE-CONTENT")
        rawBase(mute) { base =>
          for (on <- Seq(Nil, Seq("timeout"), Seq("retry", "timeout")) if on.forall(featured)) {
            // A project can have retry on, which would send a stream again.
            val features = (Seq("retry").filter(featured) ++ on).map(name => name -> om("active" -> B(on.contains(name))))
            val sdk = client(base.replace("http:", "https:"), om("connect" -> I(300), "idle" -> I(20000)),
              features = om(features*))
            lapses("connect", 300)(put(sdk, file))
            if (has("stream")) {
              lapses("connect", 300)(put(sdk, sdk.binary.stream(new ByteArrayInputStream(file), file.length.toLong)))
            }
          }
        }
      }

      add("a supplied fetch has the time that an upload from memory may take") { s =>
        val file = B8("FILE-CONTENT")
        s.answer = (_, _, _) => { Thread.sleep(400); s.record() }
        for (idle <- Seq(20000, 0)) put(sclient(s, om("connect" -> I(100), "idle" -> I(idle))), file)
        s.answer = (_, _, _) => { Thread.sleep(20000); s.record() }
        lapses("idle", 200)(put(sclient(s, om("connect" -> I(100), "idle" -> I(200))), file))
        r.foreach { r =>
          lapses("connect", 100)(bytes(handle(sclient(s, om("connect" -> I(100), "idle" -> I(20000))), r)._2))
        }
      }

      add("a call that a limit ends lets its connection go, with a signal or without") { _ =>
        for (signal <- Seq(null, new java.util.concurrent.CompletableFuture[Object]())) {
          val gone = new CountDownLatch(1)
          rawBase { socket =>
            mute(socket)
            gone.countDown()
          } { base =>
            val sdk = client(base, om("connect" -> I(300), "idle" -> I(300)))
            lapses("idle", 300)(put(sdk, B8("FILE-CONTENT"), om("signal" -> signal)))
            check(gone.await(20, TimeUnit.SECONDS), "its connection is held, signal " + signal)
          }
        }
      }
    }
    out.toSeq
  }

  // The resume block's listener: one file of SIZE bytes per version, its
  // strong (or weak) validator and digest, ranges honoured unless If-Range
  // names another version. Everything a case planned for a request is taken
  // when the request arrives, under one lock, before a byte is answered.
  final class ResumeNet(media: String) {
    var cuts: List[Int] = Nil
    var version = 1
    var weak = false
    var norange = false
    var lie = false
    var retagAfter = -1
    // A 200 with no length; a 206 ending n bytes early; a 206 of total `*`
    // whose body is n bytes short, once; no whole-file digest.
    var unsized = false
    var shortRange = 0
    var starShort = -1
    var nodigest = false
    val gets = new ArrayList[Map[String, String]]()

    private val server = new java.net.ServerSocket(0, 50, java.net.InetAddress.getLoopbackAddress)
    val base: String = "http://127.0.0.1:" + server.getLocalPort

    def reset(): Unit = synchronized {
      cuts = Nil; version = 1; weak = false; norange = false; lie = false; retagAfter = -1
      unsized = false; shortRange = 0; starShort = -1; nodigest = false
      gets.clear()
    }

    def asked(): Int = synchronized(gets.size())

    def got(i: Int): Map[String, String] = synchronized(gets.get(i))

    def tag(v: Int, w: Boolean): String = (if (w) "W/" else "") + "\"r" + v + "\""

    private val accepting = new Thread(() => {
      try while (!server.isClosed) {
        val sock = server.accept()
        val one = new Thread(() => serve(sock))
        one.setDaemon(true)
        one.start()
      }
      catch { case _: Exception => }
    })
    accepting.setDaemon(true)
    accepting.start()

    private def serve(sock: java.net.Socket): Unit = {
      try {
        val headers = headOf(sock).split("\r\n").toSeq.drop(1).flatMap { line =>
          val colon = line.indexOf(':')
          if (0 < colon) Some(line.substring(0, colon).trim.toLowerCase(java.util.Locale.ROOT) -> line.substring(colon + 1).trim) else None
        }.toMap
        val (v, w, nr, li, cut, plan) = synchronized {
          gets.add(headers)
          if (0 <= retagAfter && retagAfter < gets.size()) version = 2
          val c = cuts.headOption
          cuts = cuts.drop(1)
          (version, weak, norange, lie, c, (unsized, shortRange, starShort, nodigest))
        }
        val (uns, shortBy, starBy, nod) = plan
        val body = resumeVersion(v)
        val lines = scala.collection.mutable.ArrayBuffer("content-type: " + media, "etag: " + tag(v, w),
          "accept-ranges: bytes")
        if (!nod) lines += "repr-digest: " + sha("sha-256", body)
        val range = "^bytes=(\\d+)-(\\d*)$".r.findFirstMatchIn(headers.getOrElse("range", ""))
        val honour = range.isDefined && !nr && headers.get("if-range").forall(_ == tag(v, w))
        var status = "200 OK"
        var part = body
        var star = false
        if (honour || (li && range.isDefined)) {
          val start = range.get.group(1).toInt
          val end = (if (range.get.group(2).isEmpty) SIZE - 1 else range.get.group(2).toInt) - shortBy
          part = java.util.Arrays.copyOfRange(body, start, end + 1)
          status = "206 Partial Content"
          star = 0 <= starBy
          lines += "content-range: bytes " + start + "-" + end + "/" + (if (star) "*" else String.valueOf(SIZE))
          if (star) {
            part = java.util.Arrays.copyOf(part, part.length - starBy)
            synchronized { starShort = -1 }
          }
        }
        if (!star && !(uns && "200 OK" == status)) lines += "content-length: " + part.length
        lines += "connection: close"
        val o = sock.getOutputStream
        o.write(("HTTP/1.1 " + status + "\r\n" + lines.mkString("\r\n") + "\r\n\r\n").getBytes(Latin1))
        o.write(part, 0, cut.map(n => Math.min(n, part.length)).getOrElse(part.length))
        o.flush()
        if (cut.isDefined) Thread.sleep(20)
        // A body of no length ends where the connection does: a cut resets it.
        if (cut.isDefined && !lines.exists(_.startsWith("content-length:"))) {
          Thread.sleep(80)
          sock.setSoLinger(true, 0)
        }
      }
      catch { case _: Exception => }
      finally try sock.close() catch { case _: Exception => }
    }

    def stop(): Unit = server.close()
  }

  private def resumeVersion(v: Int): Array[Byte] = Array.tabulate[Byte](SIZE)(i => ((i * 7 + v * 31) & 255).toByte)

  private def partials(dir: Path): Seq[String] = listing(dir).filter(_.endsWith(".part"))

  private def seen(list: java.util.List[JMap[String, Object]]): JMap[String, Object] =
    om("progress" -> ((p: JMap[String, Object]) => { list.add(p); () }))

  private def token(h: Object): JMap[String, Object] = Helpers.toMapAny(call(h, "token"))

  private def save(h: Object, path: Path, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): Object =
    call(h, "save", path.toString, opts, ctrl)

  private def resumeCases(r: Option[Slot], net: ResumeNet): Seq[(String, Script => Unit)] = {
    val out = scala.collection.mutable.ArrayBuffer[(String, Script => Unit)]()
    def add(name: String)(run: Script => Unit): Unit = out += ((name, run))
    if (r.isEmpty || !has("fs")) return Nil
    val read = r.get
    val base = net.base

    if (!has("resume")) {
      add("without the resume plugin a cut save fails once, and a token is refused") { _ =>
        net.cuts = List(1000)
        val (_, h) = handle(client(base), read)
        val dir = scratch()
        refused(save(h, dir.resolve("r.bin"), om("keepPartial" -> B(true))))
        same("requests", I(1), I(net.asked()))
        same("empty", Seq(), listing(dir))
        val e = refused(save(h, dir.resolve("r.bin"), om("resume" -> om("binary$" -> "resume"))))
        same("code", "binary_feature_inactive", e.code)
        check(contains(e.getMessage, "resume plugin"), e.getMessage)
      }
      return out.toSeq
    }

    add("a cut body is asked again from where it stopped, If-Range on its validator") { _ =>
      net.cuts = List(1000)
      val (_, h) = handle(client(base), read)
      val file = scratch().resolve("r.bin")
      val progress = java.util.Collections.synchronizedList(new ArrayList[JMap[String, Object]]())
      save(h, file, null, seen(progress))
      same("file", resumeVersion(1), Files.readAllBytes(file))
      same("requests", I(2), I(net.asked()))
      same("range", "bytes=1000-" + (SIZE - 1), net.got(1).getOrElse("range", null))
      same("if-range", "\"r1\"", net.got(1).getOrElse("if-range", null))
      val last = progress.get(progress.size() - 1)
      same("count", I(SIZE), last.get("count"))
      same("attempt", I(2), last.get("attempt"))
      same("restarted", B(false), last.get("restarted"))
      same("partials", Seq(), partials(file.getParent))
    }

    add("three cuts at different offsets still make one whole file") { _ =>
      net.cuts = List(500, 20000, 9000)
      val (_, h) = handle(client(base), read)
      val file = scratch().resolve("r.bin")
      save(h, file)
      same("file", resumeVersion(1), Files.readAllBytes(file))
      same("requests", I(4), I(net.asked()))
      same("ranges", Seq("bytes=500-69999", "bytes=20500-69999", "bytes=29500-69999"),
        (1 to 3).map(i => net.got(i).getOrElse("range", null)))
    }

    add("a server that ignores the range restarts the file from zero, and says so") { _ =>
      net.cuts = List(4000)
      net.norange = true
      val (_, h) = handle(client(base), read)
      val file = scratch().resolve("r.bin")
      val progress = java.util.Collections.synchronizedList(new ArrayList[JMap[String, Object]]())
      save(h, file, null, seen(progress))
      same("file", resumeVersion(1), Files.readAllBytes(file))
      same("restarted", B(true), progress.get(progress.size() - 1).get("restarted"))
    }

    add("a file that changes between attempts is never joined: it restarts whole") { _ =>
      net.cuts = List(30000)
      net.retagAfter = 1
      val (_, h) = handle(client(base), read)
      val file = scratch().resolve("r.bin")
      save(h, file)
      same("file", resumeVersion(2), Files.readAllBytes(file))
      same("if-range", "\"r1\"", net.got(1).getOrElse("if-range", null))
    }

    add("with restart: false a changed file fails binary_changed, and leaves nothing") { _ =>
      net.cuts = List(30000)
      net.retagAfter = 1
      val (_, h) = handle(client(base, om("restart" -> B(false))), read)
      val dir = scratch()
      same("code", "binary_changed", code(save(h, dir.resolve("r.bin"))))
      same("empty", Seq(), listing(dir))
    }

    add("a cut body of no declared length takes its length from the resume") { _ =>
      net.cuts = List(1000)
      net.unsized = true
      val (_, h) = handle(client(base), read)
      val file = scratch().resolve("r.bin")
      val progress = java.util.Collections.synchronizedList(new ArrayList[JMap[String, Object]]())
      save(h, file, null, seen(progress))
      same("file", resumeVersion(1), Files.readAllBytes(file))
      same("range", "bytes=1000-", net.got(1).getOrElse("range", null))
      same("total", I(SIZE), progress.get(progress.size() - 1).get("total"))
    }

    add("a resume of no declared length that stops short of the file is refused") { _ =>
      net.cuts = List(1000)
      net.unsized = true
      net.shortRange = 100
      net.nodigest = true
      val (_, h) = handle(client(base), read)
      val dir = scratch()
      same("code", "binary_truncated", code(save(h, dir.resolve("r.bin"))))
      same("empty", Seq(), listing(dir))
    }

    add("a resume of unknown total is held to its own range, and asked again") { _ =>
      net.cuts = List(1000)
      net.unsized = true
      net.starShort = 2000
      net.nodigest = true
      val (_, h) = handle(client(base), read)
      val file = scratch().resolve("r.bin")
      save(h, file)
      same("file", resumeVersion(1), Files.readAllBytes(file))
      same("ranges", Seq("bytes=1000-", "bytes=" + (SIZE - 2000) + "-" + (SIZE - 1)),
        (1 until net.asked()).map(i => net.got(i).getOrElse("range", null)))
    }

    add("a server that answers a resume with another version is refused") { _ =>
      net.cuts = List(30000)
      net.retagAfter = 1
      net.lie = true
      val (_, h) = handle(client(base), read)
      val dir = scratch()
      same("code", "binary_truncated", code(save(h, dir.resolve("r.bin"))))
      same("empty", Seq(), listing(dir))
    }

    add("a weak validator means no resume: one request, and the failure is final") { _ =>
      net.cuts = List(1000)
      net.weak = true
      val (_, h) = handle(client(base), read)
      val dir = scratch()
      refused(save(h, dir.resolve("r.bin"), om("keepPartial" -> B(true))))
      same("requests", I(1), I(net.asked()))
      same("empty", Seq(), listing(dir))
      same("token", null, token(h))
    }

    add("the attempts option bounds the loop") { _ =>
      net.cuts = List(100, 100, 100, 100)
      val (_, h) = handle(client(base, om("attempts" -> I(3))), read)
      val dir = scratch()
      refused(save(h, dir.resolve("r.bin")))
      same("requests", I(3), I(net.asked()))
      same("empty", Seq(), listing(dir))
    }

    if (has("digest")) add("the digest is verified over the whole resumed file") { _ =>
      net.cuts = List(33333)
      val (_, h) = handle(client(base), read)
      save(h, scratch().resolve("r.bin"))
      same("digest", om("algorithm" -> "sha-256", "verified" -> B(true)), info(h).get("digest"))
    }

    add("a kept partial resumes in another client from its token") { _ =>
      net.cuts = List(5000)
      val dir = scratch()
      val file = dir.resolve("r.bin")
      val (_, first) = handle(client(base, om("attempts" -> I(1))), read)
      refused(save(first, file, om("keepPartial" -> B(true))))
      val t = token(first)
      same("offset", I(5000), t.get("offset"))
      same("size", I(SIZE), t.get("size"))
      same("etag", "\"r1\"", t.get("etag"))
      check(!String.valueOf(t).contains(dir.toString), "the token names a path")
      same("one partial", I(1), I(partials(dir).size))

      val (_, other) = handle(client(base), read)
      for (bad <- Seq("slot" -> "other", "offset" -> I(4000), "etag" -> "W/\"r1\"", "part" -> "../x.part")) {
        same("code for " + bad._1, "binary_resume_invalid",
          code(save(other, file, om("resume" -> merge(t, om(bad))))))
      }
      same("requests", I(1), I(net.asked()))
      save(other, file, om("resume" -> t))
      same("file", resumeVersion(1), Files.readAllBytes(file))
      same("range", "bytes=5000-69999", net.got(1).getOrElse("range", null))
      same("if-range", "\"r1\"", net.got(1).getOrElse("if-range", null))
      same("partials", Seq(), partials(dir))
    }

    if (has("stream")) add("stream() is not resumed: a cut stream fails once") { _ =>
      net.cuts = List(1000)
      val (_, h) = handle(client(base), read)
      val in = call(h, "stream", null, null).asInstanceOf[InputStream]
      refused(readAll(in))
      same("requests", I(1), I(net.asked()))
    }

    // The same loop against the store and its simulated faults: no socket.
    val seed = resumeVersion(3)
    def offline(netopts: JMap[String, Object], opts: JMap[String, Object] = om()): ProjectNameSDK =
      ProjectNameSDK.testSDK(om(
        "entity" -> om(read.entity -> om("p1" -> params(read.point))),
        "binary" -> om(read.entity -> om("p1" -> om((if ("" == read.slot) "$body" else read.slot) ->
          om("data" -> seed.clone(), "type" -> mediaOf(read))))),
        "net" -> netopts), SdkTestSupport.atPath(om("feature" -> om("binary" -> merge(om("active" -> B(true)), opts)))))

    add("offline: a cut in the store's answer is resumed to the whole file") { _ =>
      val (_, h) = handle(offline(om("body" -> om("cut" -> om("after" -> I(12345), "times" -> I(2))))), read)
      val file = scratch().resolve("r.bin")
      save(h, file)
      same("file", seed, Files.readAllBytes(file))
      if (has("digest")) same("verified", B(true), prop(info(h).get("digest"), "verified"))
    }

    if (has("digest")) add("offline: a corrupt byte fails the digest, and nothing is kept") { _ =>
      val (_, h) = handle(offline(om("body" -> om("corrupt" -> om("at" -> I(777))))), read)
      val dir = scratch()
      same("code", "binary_digest_mismatch", code(save(h, dir.resolve("r.bin"), om("keepPartial" -> B(true)))))
      same("empty", Seq(), listing(dir))
    }

    add("offline: a stall shorter than the idle limit is waited through") { _ =>
      val slept = java.util.Collections.synchronizedList(new ArrayList[Integer]())
      val sleep: java.util.function.IntConsumer = ms => slept.add(Integer.valueOf(ms))
      val (_, h) = handle(offline(om("sleep" -> sleep, "body" -> om("stall" -> om("after" -> I(100), "ms" -> I(5))))), read)
      val file = scratch().resolve("r.bin")
      save(h, file)
      same("file", seed, Files.readAllBytes(file))
      same("slept", "[5]", String.valueOf(slept))
    }

    out.toSeq
  }

  // The read side's resume rules, each answered by a scripted transport: a
  // token's continuation, a continuation inside one save, the kept partial
  // and the failed call's token.
  private def resumeHardening(r: Option[Slot]): Seq[(String, Script => Unit)] = {
    val out = scala.collection.mutable.ArrayBuffer[(String, Script => Unit)]()
    def add(name: String)(run: Script => Unit): Unit = out += ((name, run))
    if (r.isEmpty || !has("fs") || !has("resume")) return Nil
    val read = r.get
    val media = mediaOf(read)
    val RSIZE = 20000
    val FULL = Array.tabulate[Byte](RSIZE)(i => ((i * 11 + 17) & 255).toByte)

    def answer(s: Script, status: Int, headers: Seq[(String, String)], body: Array[Byte], broken: String = null) =
      s.reply(null, Seq(body), status = status, headers = headers, broken = broken)
    def typed(extra: (String, String)*): Seq[(String, String)] = Seq("content-type" -> media) ++ extra
    def cut(s: Script, at: Int, extra: (String, String)*) =
      answer(s, 200, typed((Seq("etag" -> "\"k1\"", "content-length" -> String.valueOf(RSIZE)) ++ extra)*),
        FULL.take(at), "cut")
    // A 206 for the rest of the file from `first`, each header overridable,
    // or left out when given as null.
    def rest(s: Script, first: Int, over: Seq[(String, String)] = Nil, body: Object = null) = {
      val headers = new LinkedHashMap[String, String]()
      typed("etag" -> "\"k1\"", "content-range" -> ("bytes " + first + "-" + (RSIZE - 1) + "/" + RSIZE),
        "content-length" -> String.valueOf(RSIZE - first)).foreach { case (k, v) => headers.put(k, v) }
      over.foreach { case (k, v) => if (v == null) headers.remove(k) else headers.put(k, v) }
      val hs = scala.collection.mutable.ArrayBuffer[(String, String)]()
      headers.forEach((k, v) => hs += (k -> v))
      body match {
        case in: InputStream => s.reply(null, Nil, status = 206, headers = hs.toSeq, extra = Seq("stream" -> in))
        case b: Array[Byte] => answer(s, 206, hs.toSeq, b)
        case _ => answer(s, 206, hs.toSeq, FULL.drop(first))
      }
    }
    def scripted(reply: (Script, Int, JMap[String, Object]) => Object): Script = {
      val s = new Script()
      s.answer = (n, _, d) => reply(s, n, d)
      s
    }
    def via(s: Script, opts: JMap[String, Object] = om()): Object = handle(sclient(s, opts), read)._2
    final case class Kept(dir: Path, file: Path, err: SdkError, token: JMap[String, Object], part: Path, h: Object) {
      def bytes(): Array[Byte] = Files.readAllBytes(part)
    }
    // A save broken at `at` bytes that kept its partial.
    def kept(at: Int = 5000): Kept = {
      val dir = scratch()
      val file = dir.resolve("k.bin")
      val h = via(scripted((s, _, _) => cut(s, at)), om("attempts" -> I(1)))
      val err = refused(save(h, file, om("keepPartial" -> B(true))))
      val t = token(h)
      Kept(dir, file, err, t, dir.resolve(String.valueOf(prop(t, "part"))), h)
    }
    def resumed(k: Kept, s: Script, opts: JMap[String, Object] = om(), t: JMap[String, Object] = null): (Object, SdkError) = {
      val h = via(s, opts)
      try { save(h, k.file, om("resume" -> (if (t == null) k.token else t))); (h, null) }
      catch { case e: Throwable => unwrapped(e) match { case se: SdkError => (h, se); case o => throw o } }
    }

    type Tally = java.util.concurrent.atomic.AtomicInteger
    def tally(): Tally = new java.util.concurrent.atomic.AtomicInteger()
    def pieces(parts: Array[Byte]*): Int => Array[Byte] = n => if (n <= parts.size) parts(n - 1) else null
    def breaking(part: Array[Byte]): Int => Array[Byte] = n => {
      if (1 < n) throw new java.io.IOException("cut")
      part
    }
    // A body read from a script, one piece at a time, that counts its closes;
    // the script ends it with null.
    def held(released: Tally, script: Int => Array[Byte]): InputStream = new InputStream {
      private var n = 0
      private var piece: Array[Byte] = Array.emptyByteArray
      private var at = 0
      override def read(): Int = {
        val one = new Array[Byte](1)
        if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
      }
      override def read(buf: Array[Byte], off: Int, len: Int): Int = {
        if (piece == null) return -1
        if (at == piece.length) {
          n += 1
          piece = script(n)
          at = 0
          if (piece == null) return -1
        }
        val k = Math.min(len, piece.length - at)
        System.arraycopy(piece, at, buf, off, k)
        at += k
        k
      }
      override def close(): Unit = released.incrementAndGet()
    }
    def opening(s: Script, released: Tally, script: Int => Array[Byte]) =
      s.reply(null, Nil, headers = typed("etag" -> "\"k1\"", "content-length" -> String.valueOf(RSIZE)),
        extra = Seq("stream" -> held(released, script)))
    def restOf(s: Script, first: Int, released: Tally, script: Int => Array[Byte]) =
      rest(s, first, Nil, held(released, script))

    // Every answer the loop leaves behind is let go once: a cut one before
    // the rest is asked for, a refused continuation as it fails, an aborted
    // one where the signal stopped it.
    add("every answer the loop leaves is let go once, a broken one before the rest is asked for") { _ =>
      val head = 5000
      val problems = scala.collection.mutable.ArrayBuffer[String]()
      def expect(good: Boolean, what: => String): Unit = if (!good) problems += what

      val (a, b, c) = (tally(), tally(), tally())
      val seenAtAsk = scala.collection.mutable.ArrayBuffer[Int]()
      val file = scratch().resolve("r.bin")
      save(via(scripted((s, n, _) => n match {
        case 1 => opening(s, a, breaking(FULL.take(head)))
        case 2 =>
          seenAtAsk += a.get
          restOf(s, head, b, breaking(FULL.slice(head, 2 * head)))
        case _ =>
          seenAtAsk += b.get
          restOf(s, 2 * head, c, pieces(FULL.drop(2 * head)))
      })), file)
      same("the file is not the whole", FULL, Files.readAllBytes(file))
      expect(Seq(1, 1) == seenAtAsk.toSeq, "cut: released before each ask " + seenAtAsk.mkString("[", ", ", "]"))
      expect(1 == a.get && 1 == b.get && 1 == c.get, "cut: released " + a + ", " + b + ", " + c)

      val (d, e) = (tally(), tally())
      val err = refused(save(via(scripted((s, n, _) =>
        if (1 == n) opening(s, d, breaking(FULL.take(head)))
        else restOf(s, head + 1, e, pieces(FULL.drop(head + 1))))), scratch().resolve("r.bin")))
      same("refused", "binary_truncated", err.code)
      expect(1 == d.get && 1 == e.get, "refused: released " + d + ", " + e)

      val f = tally()
      val signal = new java.util.concurrent.CompletableFuture[Object]()
      val stop = refused(save(via(scripted((s, _, _) =>
        opening(s, f, pieces(FULL.take(head), FULL.drop(head))))), scratch().resolve("r.bin"), null,
        om("signal" -> signal, "progress" -> ((_: JMap[String, Object]) => signal.cancel(true)))))
      same("aborted", "request_aborted", stop.code)
      expect(1 == f.get, "aborted: released " + f)

      val (g, h2) = (tally(), tally())
      val stallSeen = scala.collection.mutable.ArrayBuffer[Int]()
      val saved = scratch().resolve("r.bin")
      save(via(scripted((s, n, _) =>
        if (1 == n) opening(s, g, {
          case 1 => FULL.take(head)
          case 2 =>
            try Thread.sleep(800)
            catch { case _: InterruptedException => throw new java.io.InterruptedIOException("stalled") }
            FULL.drop(head)
          case _ => null
        })
        else {
          stallSeen += g.get
          restOf(s, head, h2, pieces(FULL.drop(head)))
        }), om("idle" -> I(200))), saved)
      same("the stalled file is not the whole", FULL, Files.readAllBytes(saved))
      expect(Seq(1) == stallSeen.toSeq && 1 == g.get && 1 == h2.get,
        "stall: at ask " + stallSeen.mkString("[", ", ", "]") + ", released " + g + ", " + h2)

      val (s1, s2) = (tally(), tally())
      val shortSeen = scala.collection.mutable.ArrayBuffer[Int]()
      val ended = scratch().resolve("r.bin")
      save(via(scripted((s, n, _) =>
        if (1 == n) opening(s, s1, pieces(FULL.take(head)))
        else {
          shortSeen += s1.get
          restOf(s, head, s2, pieces(FULL.drop(head)))
        })), ended)
      same("the short file is not the whole", FULL, Files.readAllBytes(ended))
      expect(Seq(1) == shortSeen.toSeq && 1 == s1.get && 1 == s2.get,
        "short: at ask " + shortSeen.mkString("[", ", ", "]") + ", released " + s1 + ", " + s2)
      check(problems.isEmpty, problems.mkString("; "))
    }

    add("H24: a token resume takes a 206 only as its continuation; the partial is left as it was") { _ =>
      val k = kept()
      same("first", "binary_truncated", k.err.code)
      val before = k.bytes()
      for ((name, over) <- Seq("no etag" -> Seq("etag" -> null), "a weak etag" -> Seq("etag" -> "W/\"k1\""),
          "another etag" -> Seq("etag" -> "\"k2\""), "another total" -> Seq("content-range" -> "bytes 5000-19999/30000"),
          "no total" -> Seq("content-range" -> "bytes 5000-19999/*"))) {
        val (_, e) = resumed(k, scripted((s, _, _) => rest(s, 5000, over)))
        same(name, "binary_resume_invalid", if (e == null) null else e.code)
        same(name + ": partial", before, k.bytes())
        check(!Files.exists(k.file), name + ": destination written")
      }
      val (_, e4) = resumed(k, scripted((s, _, _) => rest(s, 4000)))
      same("another first byte", "binary_resume_invalid", if (e4 == null) null else e4.code)
      same("partial", before, k.bytes())
      val (_, changed) = resumed(k, scripted((s, _, _) => answer(s, 200, typed("etag" -> "\"k2\"",
        "content-length" -> String.valueOf(RSIZE)), FULL)), om("restart" -> B(false)))
      same("changed", "binary_changed", if (changed == null) null else changed.code)
      same("partial", before, k.bytes())
      val none = scripted((s, _, _) => rest(s, 5000))
      val elsewhere = merge(k.token, om("match" -> merge(Helpers.toMapAny(k.token.get("match")), om("other" -> "p2"))))
      val (_, e5) = resumed(k, none, om(), elsewhere)
      same("another record", "binary_resume_invalid", if (e5 == null) null else e5.code)
      same("no request", I(0), I(none.calls.get))
      val (h, e6) = resumed(k, scripted((s, _, _) => rest(s, 5000, Seq("content-digest" -> sha("sha-256", FULL.drop(5000))))))
      same("saved", null, e6)
      same("file", FULL, Files.readAllBytes(k.file))
      check(B(true) != prop(info(h).get("digest"), "verified"), "a digest of the part verified the file")
      same("partials", Seq(), partials(k.dir))
    }

    add("H24: a continuation that sends more than it declared, or starts elsewhere, is final") { _ =>
      val k = kept()
      val more = scripted((s, _, _) => rest(s, 5000, Nil, FULL.drop(5000) ++ new Array[Byte](100)))
      val (_, e) = resumed(k, more)
      same("more", "binary_truncated", if (e == null) null else e.code)
      same("one request", I(1), I(more.calls.get))
      check(!Files.exists(k.file), "destination written")
      val dir = scratch()
      val s2 = scripted((s, n, _) => if (1 == n) cut(s, 5000) else rest(s, 6000))
      same("elsewhere", "binary_truncated", code(save(via(s2), dir.resolve("g.bin"))))
      same("two requests", I(2), I(s2.calls.get))
      same("empty", Seq(), listing(dir))
    }

    add("H40: a continuation is checked as the first answer is: its media type and its coding") { _ =>
      for ((name, over) <- Seq("another media type" -> Seq("content-type" -> "text/html"),
          "a coded answer" -> Seq("content-encoding" -> "gzip"))) {
        val dir = scratch()
        val file = dir.resolve("g.bin")
        val s1 = scripted((s, n, _) => if (1 == n) cut(s, 5000) else rest(s, 5000, over))
        val err = refused(save(via(s1), file, om("keepPartial" -> B(true))))
        same(name, "binary_type_unexpected", err.code)
        same(name + ": requests", I(2), I(s1.calls.get))
        check(!Files.exists(file), name + ": destination written")
        same(name + ": the continuation was written", FULL.take(5000),
          Files.readAllBytes(dir.resolve(String.valueOf(prop(err.resume, "part")))))

        val bare = scratch()
        val s2 = scripted((s, n, _) => if (1 == n) cut(s, 5000) else rest(s, 5000, over))
        same(name + ": bare", "binary_type_unexpected", code(save(via(s2), bare.resolve("g.bin"))))
        same(name + ": empty", Seq(), listing(bare))

        val k = kept()
        val before = k.bytes()
        val (_, e) = resumed(k, scripted((s, _, _) => rest(s, 5000, over)))
        same(name + ": token", "binary_type_unexpected", if (e == null) null else e.code)
        same(name + ": partial", before, k.bytes())
        check(!Files.exists(k.file), name + ": destination written from a token")
      }
    }

    if (has("digest")) add("H41: a digest on a resumed download is verified, or it does not count") { _ =>
      def part(alg: String) = sha(alg, FULL.drop(5000))
      val wrong = sha("sha-256", B8("another file"))
      def one(over: Seq[(String, String)], opts: JMap[String, Object] = om()) = {
        val k = kept()
        val before = k.bytes()
        val (h, e) = resumed(k, scripted((s, _, _) => rest(s, 5000, over)), opts)
        (k, h, e, before)
      }
      one(Seq("content-digest" -> wrong)) match { case (k1, _, e1, _) =>
        same("a wrong digest of the part", "binary_digest_mismatch", if (e1 == null) null else e1.code)
        check(!Files.exists(k1.file), "destination written")
      }

      one(Seq("content-digest" -> part("sha-256")), om("digest" -> om("required" -> B(true)))) match { case (k2, _, e2, b2) =>
        same("a digest of the part stood for the file", "binary_digest_required", if (e2 == null) null else e2.code)
        check(!Files.exists(k2.file), "destination written")
        same("partial", b2, k2.bytes())
      }
      one(Seq("content-digest" -> part("sha-256"))) match { case (_, h3, e3, _) =>
        same("saved", null, e3)
        check(B(true) != prop(info(h3).get("digest"), "verified"), "a digest of the part verified the file")
      }
      for (alg <- Seq("sha-256", "sha-512")) one(Seq("repr-digest" -> sha(alg, FULL)), om("digest" -> om("required" -> B(true)))) match {
        case (k4, h4, e4, _) =>
          same(alg, null, e4)
          same(alg + " file", FULL, Files.readAllBytes(k4.file))
          same(alg + " info", om("algorithm" -> alg, "verified" -> B(true)), info(h4).get("digest"))
      }
      one(Seq("repr-digest" -> wrong)) match { case (k5, _, e5, _) =>
        same("a wrong repr-digest", "binary_digest_mismatch", if (e5 == null) null else e5.code)
        check(!Files.exists(k5.file), "destination written")
      }

      val dir = scratch()
      val s1 = scripted((s, n, _) => if (1 == n) cut(s, 5000) else rest(s, 5000, Seq("content-digest" -> wrong)))
      same("a continuation's wrong digest", "binary_digest_mismatch", code(save(via(s1), dir.resolve("g.bin"))))
      same("empty", Seq(), listing(dir))
      val s2 = scripted((s, n, _) => if (1 == n) cut(s, 5000, "repr-digest" -> sha("sha-256", FULL))
        else rest(s, 5000, Seq("content-digest" -> part("sha-256"))))
      val h6 = via(s2)
      save(h6, dir.resolve("g.bin"))
      same("file", FULL, Files.readAllBytes(dir.resolve("g.bin")))
      same("verified", B(true), prop(info(h6).get("digest"), "verified"))
    }

    add("H25: a kept partial that is a link, has another name, or other content is refused") { _ =>
      val k = kept()
      check(k.token.get("sha256").isInstanceOf[String], "the token binds no content")
      val before = k.bytes()
      val victim = scratch().resolve("victim.bin")
      def resume(file: Path = k.file, t: JMap[String, Object] = k.token): String = {
        val s = scripted((sc, _, _) => rest(sc, 5000))
        val h = via(s)
        val e = refused(save(h, file, om("resume" -> t)))
        same("no request", I(0), I(s.calls.get))
        e.code
      }
      Files.write(victim, before)
      val away = k.part.resolveSibling(k.part.getFileName.toString + ".away")
      Files.move(k.part, away)
      val linked = try { Files.createSymbolicLink(k.part, victim); true } catch { case _: Exception => false }
      if (linked) {
        same("a link", "binary_resume_invalid", resume())
        same("victim", before, Files.readAllBytes(victim))
        Files.delete(k.part)
      }
      else println("skip H25 link: the platform made no symbolic link")
      Files.move(away, k.part)

      val hard = victim.resolveSibling("victim.bin.hard")
      val second =
        try {
          Files.getAttribute(k.part, "unix:nlink", java.nio.file.LinkOption.NOFOLLOW_LINKS)
          Files.createLink(hard, k.part)
          true
        }
        catch { case _: Exception => false }
      if (second) {
        same("a second link", "binary_resume_invalid", resume())
        Files.delete(hard)
      }
      else println("skip H25 hard link: the platform made no second link or reports no link count")

      val other = before.clone()
      other(100) = (other(100) ^ 0xff).toByte
      Files.write(k.part, other)
      same("other content", "binary_resume_invalid", resume())
      same("partial", other, k.bytes())
      Files.write(k.part, before)

      same("another destination", "binary_resume_invalid", resume(k.dir.resolve("z.bin")))
      same("a destination it prefixes", "binary_resume_invalid", resume(k.dir.resolve("k")))
      val bare = new LinkedHashMap[String, Object](k.token)
      bare.remove("sha256")
      same("no hash", "binary_resume_invalid", resume(k.file, bare))
      same("partial", before, k.bytes())
      check(!Files.exists(k.file), "destination written")
    }

    add("H25: a partial swapped for a link while it is written is never moved into place") { _ =>
      val j = kept()
      var replaced = false
      val replace = om("progress" -> ((_: JMap[String, Object]) => {
        if (!replaced) {
          replaced = true
          val other = FULL.clone()
          other(0) = (other(0) ^ 0xff).toByte
          Files.move(j.part, j.part.resolveSibling(j.part.getFileName.toString + ".away"))
          Files.write(j.part, other)
        }
        ()
      }))
      val g = via(scripted((s, _, _) => rest(s, 5000)))
      val other = refused(call(g, "save", j.file.toString, om("resume" -> j.token), replace))
      check(replaced, "no progress was reported")
      same("code", "binary_resume_invalid", other.code)
      check(!Files.exists(j.file), "another file was moved into place")

      val k = kept()
      val victim = scratch().resolve("victim.bin")
      Files.write(victim, B8("VICTIM"))
      val probe = k.dir.resolve("probe")
      val links = try { Files.createSymbolicLink(probe, victim); Files.delete(probe); true } catch { case _: Exception => false }
      if (!links) println("skip H25 swap: the platform made no symbolic link")
      else {
        var swapped = false
        val progress = om("progress" -> ((_: JMap[String, Object]) => {
          if (!swapped) {
            swapped = true
            Files.move(k.part, k.part.resolveSibling(k.part.getFileName.toString + ".away"))
            Files.createSymbolicLink(k.part, victim)
          }
          ()
        }))
        val h = via(scripted((s, _, _) => rest(s, 5000)))
        val e = refused(call(h, "save", k.file.toString, om("resume" -> k.token), progress))
        check(swapped, "no progress was reported")
        same("code", "binary_resume_invalid", e.code)
        same("victim", "VICTIM", new String(Files.readAllBytes(victim), StandardCharsets.UTF_8))
        check(!Files.exists(k.file, java.nio.file.LinkOption.NOFOLLOW_LINKS), "the destination was written")
      }
    }

    add("H26: a failed save's token is on its error, and a later save of the slot keeps it") { _ =>
      val dir = scratch()
      val s1 = scripted((s, n, d) => if (1 == n) cut(s, 7000)
        else if (Helpers.toMapAny(d.get("headers")) != null && Helpers.toMapAny(d.get("headers")).keySet().toArray
          .exists(k => "range" == String.valueOf(k).toLowerCase(java.util.Locale.ROOT))) rest(s, 7000)
        else answer(s, 200, typed("etag" -> "\"k1\""), FULL))
      val h = via(s1, om("attempts" -> I(1)))
      val err = refused(save(h, dir.resolve("a.bin"), om("keepPartial" -> B(true))))
      same("offset", I(7000), prop(err.resume, "offset"))
      check(!err.toJson().contains(dir.toString), "the error names a path")
      // The error masks a credential that the token's match holds.
      val raw = token(h)
      same("token", raw, merge(Helpers.toMapAny(err.resume), om("match" -> prop(raw, "match"))))
      save(h, dir.resolve("b.bin"))
      same("kept", raw, token(h))
      save(h, dir.resolve("a.bin"), om("resume" -> err.resume))
      same("file", FULL, Files.readAllBytes(dir.resolve("a.bin")))
      same("dropped", null, token(h))
      same("listing", Seq("a.bin", "b.bin"), listing(dir))
    }

    // The fs plugin's write or truncate swapped for a fault for one block. The
    // plugin is found through the feature, since this file compiles without it.
    def faulted[T](seam: String, fault: AnyRef)(block: => T): T = {
      val fs = Config.featurePlugins("binary").collectFirst { case p: BinaryPlugin if "fs" == p.name => p }.get
      val field = fs.getClass.getDeclaredFields.find(f => f.getName == seam || f.getName.endsWith("$" + seam)).get
      field.setAccessible(true)
      val real = field.get(fs)
      field.set(fs, fault)
      try block finally field.set(fs, real)
    }
    // A disk that fills: the first write passes, the second writes half of
    // what it is given, and every one after fails.
    def filling(): (FileChannel, ByteBuffer, Long) => Int = {
      var calls = 0
      (channel, data, at) => {
        calls += 1
        if (2 < calls) throw new java.io.IOException("No space left on device")
        val some = data.duplicate()
        if (2 == calls) some.limit(some.position() + some.remaining() / 2)
        val wrote = channel.write(some, at)
        data.position(data.position() + wrote)
        wrote
      }
    }
    def stuck(calls: Tally): (FileChannel, Long) => Unit = (_, _) => {
      calls.incrementAndGet()
      throw new java.io.IOException("Input/output error")
    }
    // The whole file, with a strong validator, a quarter at a time.
    def quarters(s: Script) = {
      val q = RSIZE / 4
      opening(s, tally(), pieces(FULL.slice(0, q), FULL.slice(q, 2 * q), FULL.slice(2 * q, 3 * q), FULL.drop(3 * q)))
    }

    add("H44: a write that fails partway through a chunk keeps the partial its token resumes") { _ =>
      val dir = scratch()
      val file = dir.resolve("w.bin")
      val s1 = scripted((s, _, _) => quarters(s))
      val h = via(s1)
      val err = faulted("pwrite", filling()) { refused(save(h, file, om("keepPartial" -> B(true)))) }
      same("code", "binary_path_refused", err.code)
      same("a failed write was asked for again", I(1), I(s1.calls.get))
      val token = Helpers.toMapAny(err.resume)
      def offsetOf(t: JMap[String, Object]) = prop(t, "offset").asInstanceOf[java.lang.Number].longValue
      check(token != null && 0 < offsetOf(token), "the error carries no token")
      val offset = offsetOf(token)
      val part = dir.resolve(String.valueOf(prop(token, "part")))
      check(Files.exists(part), "the token's partial is gone")
      val held = Files.size(part)
      check(held == offset, "the partial holds " + held + " bytes, its token " + offset)
      save(via(scripted((s, _, _) => rest(s, offset.toInt))), file, om("resume" -> token))
      same("file", FULL, Files.readAllBytes(file))
      same("partials", Seq(), partials(dir))
    }

    add("H44: a partial that cannot be rolled back is not kept") { _ =>
      val dir = scratch()
      val file = dir.resolve("w.bin")
      val h = via(scripted((s, _, _) => quarters(s)))
      val truncations = tally()
      val err = faulted("pwrite", filling()) {
        faulted("ftruncate", stuck(truncations)) { refused(save(h, file, om("keepPartial" -> B(true)))) }
      }
      same("code", "binary_path_refused", err.code)
      check(err.resume == null, "the error carries a token from " + prop(err.resume, "offset"))
      check(token(h) == null, "the client holds a token for the slot")
      same("a partial is left beside the destination", Seq(), partials(dir))
      check(!Files.exists(file), "the destination was written")
      check(0 < truncations.get, "the partial was never cut back")
    }

    add("H44: a restart whose truncation fails lets its answer go") { _ =>
      val dir = scratch()
      val released = tally()
      val s1 = scripted((s, n, _) => if (1 == n) cut(s, 5000)
        else s.reply(null, Nil, headers = typed("etag" -> "\"k2\"", "content-length" -> String.valueOf(RSIZE)),
          extra = Seq("stream" -> held(released, pieces(FULL)))))
      val h = via(s1)
      val err = faulted("ftruncate", stuck(tally())) { refused(save(h, dir.resolve("g.bin"), om("keepPartial" -> B(true)))) }
      same("code", "binary_path_refused", err.code)
      same("calls", I(2), I(s1.calls.get))
      check(1 == released.get, "the restart's answer was let go " + released.get + " time(s)")
      same("a partial is left beside the destination", Seq(), partials(dir))
      check(token(h) == null, "the client holds a token for the slot")
    }

    out.toSeq
  }

  // Upload sessions: every session entity this SDK has, in its dialect,
  // against one listener that serves both dialects by path and misbehaves
  // when a case asks it to, and against sessions scripted on system.fetch.
  // A session entity is found by the marker the generator writes on its class.

  // ---- the arguments block ----

  private val KINDS = Seq("query", "header", "cookie")

  // Headers that state a transfer's length, range or condition.
  private lazy val TRANSFERHEADERS =
    Set("accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range")

  // Headers that the client, a transfer, or a feature that is on, sends by itself.
  private lazy val SETHEADERS = TRANSFERHEADERS ++ Set("accept", "content-digest", "content-type", "cookie",
    "idempotency-key", "repr-digest", "traceparent", "user-agent", "x-client-id", "x-request-id", "x-span-id",
    "x-trace-id") ++ namesOf(prop(Config.sharedConfig().get("options"), "headers")).map(name => cased("header", name))

  private def namesOf(v: Object): Seq[String] = Helpers.toMapAny(v) match {
    case null => Nil
    case m => m.keySet().toArray(Array.empty[String]).toSeq
  }

  private val ARGFILE = B8("FILE-" + "z" * 995)

  private final case class Arg(kind: String, name: String, wire: String, value: Object, needed: Boolean) {
    def changed: Arg = copy(value = value match {
      case n: java.lang.Integer => I(n.intValue + 100)
      case s: String => s + "x"
      case other => other
    })

    def is(other: Arg): Boolean = kind == other.kind && name == other.name && wire == other.wire
  }

  def entityPoints(ename: String, opname: String): Seq[JMap[String, Object]] =
    listOf(prop(prop(prop(prop(Config.sharedConfig().get("entity"), ename), "op"), opname), "points"))
      .map(Helpers.toMapAny).filter(_ != null)

  private def declaredOf(point: JMap[String, Object], kind: String): Seq[JMap[String, Object]] =
    listOf(prop(point.get("args"), kind)).map(Helpers.toMapAny).filter(_ != null)

  private def existOf(point: JMap[String, Object]): Seq[String] =
    listOf(prop(point.get("select"), "exist")).map(name => String.valueOf(name))

  private def everyArg(point: JMap[String, Object]): Seq[JMap[String, Object]] =
    Seq("params", "query", "header", "cookie").flatMap(kind => declaredOf(point, kind))

  private def argName(arg: JMap[String, Object]): String = String.valueOf(arg.get("name"))

  private def argWire(arg: JMap[String, Object]): String =
    arg.get("orig") match { case s: String if s.nonEmpty => s; case _ => argName(arg) }

  // Whether a call reaches a slot's endpoint without a transfer header, for which the
  // suite has no value: else it is left out, by name. A call reaches its operation's
  // only endpoint, and the only one without an action, whatever it lacks.
  private def reached(slot: Slot): Boolean = {
    val rivals = entityPoints(slot.entity, slot.op).count(one => "" != slot.slot || "" == slotName(one))
    val needs = declaredOf(slot.point, "header").filter(arg => existOf(slot.point).contains(argName(arg)))
      .map(argWire).find(wire => 1 < rivals && TRANSFERHEADERS.contains(cased("header", wire)))
    needs.foreach(wire => println("binary: " + slot.entity + "." + slot.op +
      (if ("" == slot.slot) "" else ":" + slot.slot) + " left out, its endpoint requires " + wire))
    needs.isEmpty
  }

  // What a slot's entity holds: what the endpoint requires, less each transfer header, and
  // less any other header sent by itself where the endpoint is its operation's only one.
  def held(slot: Slot): JMap[String, Object] = {
    val out = params(slot.point)
    val sent = if (1 == entityPoints(slot.entity, slot.op).size) SETHEADERS else TRANSFERHEADERS
    declaredOf(slot.point, "header").filter(arg => sent.contains(cased("header", argWire(arg))))
      .foreach(arg => out.remove(argName(arg)))
    out
  }

  // A value of its own for the nth argument, where its type is a plain one.
  private def plainValue(arg: JMap[String, Object], n: Int): Object =
    String.valueOf(arg.get("type")).filter(_.isLetter) match {
      case "STRING" | "ANY" => "a" + n
      case "INTEGER" | "NUMBER" => I(10 + n)
      case "BOOLEAN" => B(true)
      case _ => null
    }

  // The arguments an endpoint takes outside its path that hold one plain value,
  // each by a name no other one has.
  private def slotArgs(point: JMap[String, Object]): Seq[Arg] = {
    val out = scala.collection.mutable.ArrayBuffer[Arg]()
    val names = everyArg(point).map(argName)
    for (kind <- KINDS; arg <- declaredOf(point, kind)) {
      val name = argName(arg)
      val wire = argWire(arg)
      val value = plainValue(arg, out.size)
      if (value != null && 1 == names.count(_ == name) &&
          !("header" == kind && SETHEADERS.contains(cased(kind, wire)))) {
        out += Arg(kind, name, wire, value, existOf(point).contains(name))
      }
    }
    out.toSeq
  }

  private def changedArgs(args: Seq[Arg], kinds: Seq[String]): Seq[Arg] =
    args.map(arg => if (kinds.contains(arg.kind)) arg.changed else arg)

  private def namedArgs(args: Seq[Arg]): JMap[String, Object] = om(args.map(arg => (arg.name, arg.value))*)

  private def cased(kind: String, name: String): String =
    if ("header" == kind) name.toLowerCase(java.util.Locale.ROOT) else name

  private def sentPairs(text: String, between: String): Seq[(String, String)] =
    text.split(between).toSeq.map(pair => pair.trim.split("=", 2)).filter(pair => 2 == pair.length)
      .map(pair => (URLDecoder.decode(pair(0), StandardCharsets.UTF_8), URLDecoder.decode(pair(1), StandardCharsets.UTF_8)))

  // What a request carries under any name of these arguments, and what it is to.
  private def carriedArgs(url: String, fetchdef: JMap[String, Object], args: Seq[Arg]): Seq[String] = {
    val headers = Helpers.toMapAny(fetchdef.get("headers"))
    KINDS.flatMap { kind =>
      val pairs: Seq[(String, String)] = kind match {
        case "query" => sentPairs(url.substring(url.indexOf('?') + 1), "&")
        case "cookie" => sentPairs(SCALAPACKAGE.core.Response.headerValue(headers, "cookie"), ";")
        case _ => headers.keySet().toArray(Array.empty[String]).toSeq.map(name => (name, String.valueOf(headers.get(name))))
      }
      pairs.map { case (name, value) => (cased(kind, name), value) }
        .filter { case (name, _) => !("header" == kind && SETHEADERS.contains(name)) &&
          args.exists(arg => name == cased(kind, arg.name) || name == cased(kind, arg.wire)) }
        .map { case (name, value) => kind + " " + name + "=" + value }
    }.sorted
  }

  private def expectedArgs(args: Seq[Arg]): Seq[String] =
    args.map(arg => arg.kind + " " + cased(arg.kind, arg.wire) + "=" + arg.value).sorted

  // The slot's handle on an entity that holds `matched` alone, and the
  // requests it sent. A read is cut short at each of `cuts` in turn, or
  // answered by a record.
  private final class ArgCall(slot: Slot, args: Seq[Arg], matched: JMap[String, Object], cuts: Seq[Int] = Nil,
      record: Boolean = false, opts: JMap[String, Object] = om(), features: JMap[String, Object] = om(),
      defaults: JMap[String, Object] = om()) {
    private val left = scala.collection.mutable.Queue[Int](cuts*)
    private val script = new Script()
    script.answer = (_, _, d) => {
      drain(d.get("body"))
      if (record || "load" != slot.op) script.record() else part(d)
    }
    private val sdk = client("http://api.test", opts,
      om("system" -> om("fetch" -> script.fetch), "params" -> defaults), features)
    val (ent, h) = handle(sdk, slot, matched)

    private def part(d: JMap[String, Object]): Object = {
      val range = "^bytes=(\\d+)-(\\d+)$".r.findFirstMatchIn(
        SCALAPACKAGE.core.Response.headerValue(d.get("headers"), "range"))
      val start = range.map(_.group(1).toInt).getOrElse(0)
      val end = range.map(_.group(2).toInt).getOrElse(ARGFILE.length - 1)
      val body = ARGFILE.slice(start, end + 1)
      val headers = Seq("etag" -> ETAG, "content-length" -> String.valueOf(body.length)) ++
        (if (range.isEmpty) Nil else Seq("content-range" -> ("bytes " + start + "-" + end + "/" + ARGFILE.length)))
      script.reply(mediaOf(slot), Seq(if (left.isEmpty) body else body.take(left.dequeue())),
        if (range.isEmpty) 200 else 206, headers)
    }

    def send(ctrl: JMap[String, Object] = null): Unit = {
      if ("load" == slot.op) bytes(h, null, ctrl)
      else call(h, "put", sdk.binary.bytes(ARGFILE), null, ctrl)
    }

    def carried(want: Seq[String]*): Unit = {
      val got = (0 until script.defs.size).map(i => carriedArgs(script.defs.get(i)._1, script.defs.get(i)._2, args))
      check(want.toList == got.toList, "the requests carried " + got.toList + ", not " + want.toList)
    }

    def saved(file: Path, opts: JMap[String, Object] = null): Unit = {
      save(h, file, opts)
      same("the saved file", ARGFILE, Files.readAllBytes(file))
      Files.delete(file)
    }
  }

  // Each call through a slot's handle takes the query, header and cookie
  // arguments of its endpoint from the entity's match.
  private def argumentCases(slot: Slot): Seq[(String, Script => Unit)] = {
    val args = slotArgs(slot.point)
    val points = entityPoints(slot.entity, slot.op)
    if (args.isEmpty || 1 != points.count(p => slot.slot == slotName(p))) return Nil

    val out = scala.collection.mutable.ArrayBuffer[(String, Script => Unit)]()
    def add(name: String)(run: => Unit): Unit = out += ((slot.entity + "." + slot.op + ":" +
      (if ("" == slot.slot) "(unnamed)" else slot.slot) + ": " + name, (_: Script) => run))
    val reads = "load" == slot.op
    val needed = args.filter(_.needed)
    // The client's params are strings and numbers.
    val query = args.filter(arg => "query" == arg.kind && java.lang.Boolean.TRUE != arg.value)
    def matching(some: Seq[Arg]): JMap[String, Object] = merge(held(slot), namedArgs(some))
    def lacking(gone: Seq[Arg]): JMap[String, Object] = {
      val matched = matching(args)
      gone.foreach(arg => matched.remove(arg.name))
      matched
    }

    add("each argument the match holds is sent once, by its own name") {
      val sent = new ArgCall(slot, args, matching(args))
      sent.send()
      if (reads) {
        bytes(sent.h, om("range" -> om("start" -> I(0), "length" -> I(5))))
        if (has("stream")) readAll(call(sent.h, "stream", null, null).asInstanceOf[InputStream])
      }
      sent.carried(Seq.fill(if (!reads) 1 else if (has("stream")) 3 else 2)(expectedArgs(args))*)
    }

    add("an argument the match leaves out is not sent") {
      val sent = new ArgCall(slot, args, matching(needed))
      sent.send()
      sent.carried(expectedArgs(needed))
    }

    val names = everyArg(slot.point).map(argName)
    val renamed = args.filter(arg => !names.contains(arg.wire))
    if (renamed.nonEmpty) add("the match may hold an argument by the name it is sent under") {
      val matched = matching(args)
      renamed.foreach { arg =>
        matched.remove(arg.name)
        matched.put(arg.wire, arg.value)
      }
      val sent = new ArgCall(slot, args, matched)
      sent.send()
      sent.carried(expectedArgs(args))
    }

    add("a call leaves the match as it was, and the next one sends what it then holds") {
      val others = changedArgs(args, KINDS)
      val sent = new ArgCall(slot, args, matching(args))
      sent.send()
      sent.send()
      same("the match", matching(args), sent.ent.matchArgs())
      sent.ent.matchArgs(matching(others))
      sent.send()
      sent.carried(expectedArgs(args), expectedArgs(args), expectedArgs(others))
    }

    args.find(arg => "header" == arg.kind).foreach { header =>
      add("a header the call passes itself is sent instead") {
        val sent = new ArgCall(slot, args, matching(args))
        sent.send(om("headers" -> om(header.wire -> "own")))
        sent.carried(expectedArgs(args.map(arg => if (arg.is(header)) arg.copy(value = "own") else arg)))
      }
    }

    if (query.nonEmpty) add("the match comes before the client's params, which give what it lacks") {
      val sent = new ArgCall(slot, args, matching(args), defaults = namedArgs(changedArgs(query, KINDS)))
      sent.send()
      sent.ent.matchArgs(lacking(query))
      sent.send()
      sent.carried(expectedArgs(args), expectedArgs(changedArgs(args, Seq("query"))))
    }

    // An operation's only endpoint is taken whatever the match lacks.
    if (needed.nonEmpty && "" != slot.slot && 1 < points.size) {
      add("a required argument the match lacks stops the call before a request") {
        val sent = new ArgCall(slot, args, lacking(Seq(needed.last)))
        same("code", "point_no_match", code(sent.send()))
        sent.carried()
      }
    }

    val load = entityPoints(slot.entity, "load")
      .find(p => "" == slotName(p) && java.lang.Boolean.TRUE != prop(p.get("response"), "binary")).getOrElse(om())
    val shared = args.filter(arg => !existOf(load).contains(arg.name) &&
      declaredOf(load, arg.kind).exists(one => arg.name == argName(one)))
    if (shared.nonEmpty) add("the entity's own load takes them from its call alone") {
      val sent = new ArgCall(slot, shared, matching(args), record = true)
      sent.ent.load(params(load), null)
      sent.ent.load(merge(params(load), namedArgs(shared)), null)
      sent.carried(Nil, expectedArgs(shared))
    }

    // What every call gives, each a value of its type where that is a plain one.
    val plain = everyArg(slot.point).filter(arg => held(slot).containsKey(argName(arg)))
      .map(arg => (argName(arg), plainValue(arg, 0)))
    if (featured("validate") && plain.forall(_._2 != null)) add("validate passes what the match holds, strict or not") {
      val matched = merge(held(slot), om(plain*), namedArgs(args))
      for (strict <- Seq(false, true)) {
        val sent = new ArgCall(slot, args, matched,
          features = om("validate" -> om("active" -> B(true), "strict" -> B(strict))))
        sent.send()
        sent.carried(expectedArgs(args))
      }
    }

    if (reads && has("fs") && has("resume")) {
      add("a save that is resumed sends them on each request, from a kept token too") {
        val file = tmpdir().resolve("args.bin")
        val whole = new ArgCall(slot, args, matching(args), cuts = Seq(400))
        whole.saved(file)
        whole.carried(expectedArgs(args), expectedArgs(args))

        val first = new ArgCall(slot, args, matching(args), cuts = Seq(400), opts = om("attempts" -> I(1)))
        val err = refused(save(first.h, file, om("keepPartial" -> B(true))))
        check(err.resume != null, shown(err))
        val next = new ArgCall(slot, args, matching(args))
        next.saved(file, om("resume" -> err.resume))
        next.carried(expectedArgs(args))
      }
    }
    out.toSeq
  }

  private val SSIZE = 5000

  private val SSIGNED = "q8Zt4LmW2xYb"

  final case class SessionRef(entity: String, path: String, dialect: String)

  private final class SKept(val id: String, val size: Long, val dialect: String, val location: String) {
    var bytes: Array[Byte] = Array.emptyByteArray
  }

  private final case class SPatch(headers: Map[String, String], length: Int)

  private def sessionContent(seed: Int): Array[Byte] = Array.tabulate[Byte](SSIZE)(i => ((i * 13 + seed) & 255).toByte)

  private def isSession(ent: Object): Boolean = ent.isInstanceOf[SCALAPACKAGE.core.BinarySessionEntity]

  // An upload in parts has a suite of its own.
  private lazy val SESSIONS: Seq[SessionRef] = {
    val entities = Helpers.toMapAny(Config.sharedConfig().get("entity"))
    if (entities == null) Nil
    else entities.keySet().toArray(Array.empty[String]).sorted.toSeq.flatMap { ename =>
      try {
        val ent = entity(client("http://127.0.0.1:1"), ename)
        if (!isSession(ent)) None
        else {
          val dialect = String.valueOf(Helpers.toMapAny(call(ent, "token")).get("dialect"))
          val create = Helpers.toMapAny(Helpers.toMapAny(Helpers.toMapAny(entities.get(ename)).get("op")).get("create"))
          listOf(if (create == null) null else create.get("points")).headOption.filter(_ => "parts" != dialect).map { p =>
            SessionRef(ename, listOf(Helpers.toMapAny(p).get("parts")).map("/" + _).mkString, dialect)
          }
        }
      }
      catch { case _: Exception => None }
    }
  }

  // The listener serves one connection per thread: what a case plans for a
  // request is read under this lock as it arrives, before a byte is answered.
  private val SPLAN = new Object()
  @volatile private var sfault: String = null
  private val SKEPT = new LinkedHashMap[String, SKept]()
  private val SPATCHES = java.util.Collections.synchronizedList(new ArrayList[SPatch]())
  private val SREADS = java.util.Collections.synchronizedList(new ArrayList[String]())
  private var sserver: java.net.ServerSocket = null
  private var selsewhere: java.net.ServerSocket = null
  private var sbase = ""
  private var sother = ""

  private def plan(what: String): Unit = SPLAN.synchronized { sfault = what }

  private def slisten(): Unit = synchronized {
    if (sserver != null) return
    sserver = new java.net.ServerSocket(0, 50, java.net.InetAddress.getByName("127.0.0.1"))
    selsewhere = new java.net.ServerSocket(0, 50, java.net.InetAddress.getByName("localhost"))
    saccept(sserver, sserve)
    saccept(selsewhere, socket =>
      try {
        socket.getOutputStream.write("HTTP/1.1 500 S\r\ncontent-length: 0\r\nconnection: close\r\n\r\n".getBytes(Latin1))
        socket.close()
      }
      catch { case _: java.io.IOException => })
    sbase = "http://127.0.0.1:" + sserver.getLocalPort
    sother = "http://localhost:" + selsewhere.getLocalPort
  }

  private def saccept(listener: java.net.ServerSocket, serve: java.net.Socket => Unit): Unit = {
    val t = new Thread(() => {
      var open = true
      while (open && !listener.isClosed) {
        try {
          val socket = listener.accept()
          val one = new Thread(() => serve(socket))
          one.setDaemon(true)
          one.start()
        }
        catch { case _: java.io.IOException => open = false }
      }
    })
    t.setDaemon(true)
    t.start()
  }

  private def sstop(): Unit =
    for (one <- Seq(sserver, selsewhere)) try if (one != null) one.close() catch { case _: Exception => }

  private def sline(in: InputStream): String = {
    val out = new StringBuilder()
    var b = in.read()
    while (0 <= b) {
      if ('\n' == b) return out.toString.stripSuffix("\r")
      out.append(b.toChar)
      b = in.read()
    }
    if (out.isEmpty) null else out.toString
  }

  private def sbody(in: InputStream, headers: Map[String, String], stop: Int): Array[Byte] = {
    val out = new ByteArrayOutputStream()
    if ("chunked".equalsIgnoreCase(headers.getOrElse("transfer-encoding", ""))) {
      var size = sline(in)
      while (size != null) {
        val n = Integer.parseInt(size.split(";")(0).trim, 16)
        if (0 == n) { sline(in); return out.toByteArray }
        out.write(in.readNBytes(n))
        sline(in)
        if (0 <= stop && stop <= out.size) return out.toByteArray
        size = sline(in)
      }
      return out.toByteArray
    }
    val length = headers.getOrElse("content-length", "0").toLong
    val buf = new Array[Byte](500)
    var more = true
    while (more && out.size < length) {
      val n = in.read(buf, 0, Math.min(buf.length.toLong, length - out.size).toInt)
      if (n < 0) more = false
      else {
        out.write(buf, 0, n)
        if (0 <= stop && stop <= out.size) more = false
      }
    }
    out.toByteArray
  }

  private def sanswer(out: java.io.OutputStream, status: Int, headers: Seq[(String, String)], json: String): Unit = {
    val body = if (json == null) Array.emptyByteArray else json.getBytes(StandardCharsets.UTF_8)
    val head = new StringBuilder("HTTP/1.1 " + status + " S\r\n")
    headers.foreach { case (k, v) => head.append(k).append(": ").append(v).append("\r\n") }
    if (json != null) head.append("content-type: application/json\r\n")
    head.append("content-length: ").append(body.length).append("\r\nconnection: close\r\n\r\n")
    out.write(head.toString.getBytes(Latin1))
    out.write(body)
    out.flush()
  }

  private def srecord(k: SKept): String =
    "{\"id\":\"" + k.id + "\",\"size\":" + k.size + ",\"offset\":" + k.bytes.length + "}"

  private def sserve(socket: java.net.Socket): Unit =
    try {
      val in = socket.getInputStream
      val request = sline(in)
      if (request == null) return
      val parts = request.split(" ")
      val method = parts(0)
      val url = parts(1).split("\\?")(0)
      val hb = scala.collection.mutable.Map[String, String]()
      var h = sline(in)
      while (h != null && h.nonEmpty) {
        val colon = h.indexOf(':')
        if (0 < colon) hb.put(h.substring(0, colon).trim.toLowerCase(java.util.Locale.ROOT), h.substring(colon + 1).trim)
        h = sline(in)
      }
      // Who leaves before its request is whole has asked nothing.
      if (h == null) return
      val headers = hb.toMap
      val planned = SPLAN.synchronized {
        val p = sfault
        if ("PATCH" == method && ("drop" == p || "advance" == p)) sfault = null
        p
      }
      val dialect = SESSIONS.find(r => url.startsWith(r.path)).map(_.dialect).getOrElse("")
      val id = url.substring(url.lastIndexOf('/') + 1)
      val out = socket.getOutputStream

      if ("drop" == planned && "PATCH" == method) {
        val got = sbody(in, headers, 1000)
        SKEPT.synchronized {
          val k = SKEPT.get(id)
          if (k != null) k.bytes = k.bytes ++ got.take(600)
        }
        socket.setSoLinger(true, 0)
        return
      }

      val body = sbody(in, headers, -1)
      val own = if ("tus" == dialect) Seq("tus-resumable" -> "1.0.0") else Nil
      if ("POST" == method) {
        val spec = Helpers.toMapAny(SCALAPACKAGE.utility.Json.parse(new String(body, StandardCharsets.UTF_8)))
        val k = SKEPT.synchronized {
          val made = "s" + SKEPT.size
          val location = if ("elsewhere" == planned) sother + url + "/" + made + "?signature=" + SSIGNED
            else url + "/" + made
          val one = new SKept(made, spec.get("size").asInstanceOf[Number].longValue, dialect, location)
          SKEPT.put(made, one)
          one
        }
        sanswer(out, 201, own :+ ("location" -> k.location), srecord(k))
        return
      }
      val k = SKEPT.synchronized(SKEPT.get(id))
      if (k == null || "expire" == planned || ("lapse" == planned && "PATCH" == method)) {
        sanswer(out, 404, Nil, "{\"error\":\"gone\"}")
        return
      }
      if ("GET" == method) {
        SREADS.add(id)
        SKEPT.synchronized {
          val hs = own ++ (if ("ietf" == k.dialect) Seq("upload-offset" -> String.valueOf(k.bytes.length)) else Nil) ++
            (if ("limit" == planned) Seq("upload-limit" -> "max-append-size=1024") else Nil)
          sanswer(out, 200, hs, srecord(k))
        }
        return
      }
      if ("DELETE" == method) {
        SKEPT.synchronized(SKEPT.remove(id))
        sanswer(out, 204, own, null)
        return
      }
      SPATCHES.add(SPatch(headers, body.length))
      val mtype = headers.getOrElse("content-type", "")
      if ("tus" == k.dialect && ("1.0.0" != headers.getOrElse("tus-resumable", "") ||
          "application/offset+octet-stream" != mtype)) {
        sanswer(out, 412, own, null)
        return
      }
      if ("ietf" == k.dialect && ("11" != headers.getOrElse("upload-draft-interop-version", "") ||
          "application/partial-upload" != mtype)) {
        sanswer(out, 400, Nil, null)
        return
      }
      SKEPT.synchronized {
        if ("advance" == planned) k.bytes = k.bytes ++ body.take(100)
        val offset = headers.getOrElse("upload-offset", "-1").toLong
        if (offset != k.bytes.length) {
          sanswer(out, 409, own ++ Seq("upload-offset" -> String.valueOf(k.bytes.length)) ++
            (if ("ietf" == k.dialect) Seq("upload-complete" -> "?0") else Nil), null)
        }
        else {
          k.bytes = k.bytes ++ body
          val complete = k.bytes.length == k.size
          if ("ietf" == k.dialect && complete != ("?1" == headers.getOrElse("upload-complete", ""))) {
            sanswer(out, 400, Nil, null)
          }
          else {
            sanswer(out, 204, own ++ Seq("upload-offset" -> String.valueOf(k.bytes.length)) ++
              (if ("ietf" == k.dialect) Seq("upload-complete" -> (if (complete) "?1" else "?0")) else Nil), null)
          }
        }
      }
    }
    catch { case _: Exception => }
    finally try socket.close() catch { case _: Exception => }

  private def sclientOf(url: String, opts: JMap[String, Object] = om(), sdkopts: JMap[String, Object] = om()): ProjectNameSDK =
    client(url, opts, sdkopts)

  private def sessionOpts(kv: (String, Object)*): JMap[String, Object] = om("session" -> om(kv*))

  private def opened(sdk: ProjectNameSDK, ref: SessionRef, size: Long): SdkEntity = {
    val ent = entity(sdk, ref.entity)
    ent.create(om("size" -> java.lang.Long.valueOf(size)), null)
    ent
  }

  private def send(ent: Object, source: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): Object =
    call(ent, "send", source, opts, ctrl)

  private def stoken(ent: Object): JMap[String, Object] = Helpers.toMapAny(call(ent, "token"))

  private def sresume(ent: Object, token: Object): Object = call(ent, "resume", token)

  private def stored(ent: SdkEntity): Array[Byte] = {
    val id = String.valueOf(Helpers.toMapAny(ent.data()).get("id"))
    SKEPT.synchronized { val k = SKEPT.get(id); if (k == null) null else k.bytes.clone() }
  }

  private def splugin(ref: SessionRef): String = if ("tus" == ref.dialect) "session-tus" else "session-rufh"

  private val HELD = "send() takes the arguments its entity's match holds"

  // The arguments outside their path that both endpoints send() calls declare.
  private def sessionArgs(ref: SessionRef): Seq[Arg] = {
    val read = entityPoints(ref.entity, "load").headOption.map(p => slotArgs(p)).getOrElse(Nil)
    val append = Seq("update", "patch", "create").flatMap(opname => entityPoints(ref.entity, opname))
      .find(p => rawBinary(p.get("body"))).map(p => slotArgs(p)).getOrElse(Nil)
    read.filter(arg => append.exists(one => one.is(arg)))
  }

  private def masked(sdk: ProjectNameSDK, value: Object): String =
    SCALAPACKAGE.utility.struct.Struct.jsonify(sdk.getUtility().clean(sdk.getRootCtx(), value))

  private def chunked(content: Array[Byte], size: Int): Iterator[Array[Byte]] = content.grouped(size).toList.iterator

  private def sha256Of(bytes: Array[Byte]): String =
    Base64.getEncoder.encodeToString(MessageDigest.getInstance("SHA-256").digest(bytes))

  private def conflicted(what: => Any, why: String): SdkError = {
    val err = refused(what)
    same(why + ": code (" + err.getMessage + ")", "binary_session_conflict", err.code)
    same(why + ": status", I(409), I(err.status))
    err
  }

  private def num(v: Object): Long = v match { case n: java.lang.Number => n.longValue; case _ => -1L }

  private final case class Said(status: Int, headers: Seq[(String, String)], body: String)

  // A session server on system.fetch that keeps one upload and answers as
  // its dialect does, unless the case's script answers first.
  private final class Scripted(val ref: SessionRef, onRead: Scripted => Said = null,
      onAppend: (Scripted, Long, Array[Byte], Boolean) => Said = null) {
    var size = 0L
    var bytes: Array[Byte] = Array.emptyByteArray
    var patches = 0
    var reads = 0
    val puts = new ArrayList[String]()
    var complete = false
    var location: String = null
    var asked = ""

    def tus: Boolean = "tus" == ref.dialect

    def done(d: Boolean): Seq[(String, String)] = if (tus) Nil else Seq("upload-complete" -> (if (d) "?1" else "?0"))

    // The JSON-producing member as well as the body text: the pipeline reads the record from either.
    def say(said: Said): JMap[String, Object] = {
      val hs = new LinkedHashMap[String, Object]()
      hs.put("content-type", "application/json")
      if (tus) hs.put("tus-resumable", "1.0.0")
      if (said.headers != null) said.headers.foreach { case (k, v) => hs.put(k, v) }
      val text = if (said.body == null) "" else said.body
      val json: Supplier[Object] = () => if (text.isEmpty) null else SCALAPACKAGE.utility.Json.parse(text)
      om("status" -> I(said.status), "statusText" -> "S", "headers" -> hs, "body" -> text, "json" -> json)
    }

    def record(): String = "{\"id\":\"s1\",\"size\":" + size + ",\"offset\":" + bytes.length + "}"

    val fetch: BiFunction[String, JMap[String, Object], Object] = (url, d) => synchronized {
      val method = String.valueOf(d.getOrDefault("method", "GET")).toUpperCase(java.util.Locale.ROOT)
      val body = drain(d.get("body"))
      val headers = d.get("headers")
      if ("POST" == method) {
        size = Helpers.toMapAny(SCALAPACKAGE.utility.Json.parse(new String(body, StandardCharsets.UTF_8)))
          .get("size").asInstanceOf[Number].longValue
        complete = tus && 0 == size
        asked = url
        say(Said(201, Seq("location" -> (if (location != null) location else URI.create(url).getPath + "/s1")),
          "{\"id\":\"s1\",\"size\":" + size + ",\"offset\":0}"))
      }
      else if ("GET" == method) {
        reads += 1
        val said = if (onRead == null) null else onRead(this)
        say(if (said != null) said
          else Said(200, done(complete) :+ ("upload-offset" -> String.valueOf(bytes.length)), record()))
      }
      else {
        patches += 1
        val flag = SCALAPACKAGE.core.Response.headerValue(headers, "upload-complete")
        puts.add(flag)
        val offset = SCALAPACKAGE.core.Response.headerValue(headers, "upload-offset").toLong
        val last = "?1" == flag
        val scripted = if (onAppend == null) null else onAppend(this, offset, body, last)
        if (scripted != null) say(scripted)
        else if (offset != bytes.length) say(Said(409, Seq("upload-offset" -> String.valueOf(bytes.length)), null))
        else {
          bytes = bytes ++ body
          complete = bytes.length == size && (tus || last)
          say(Said(204, done(complete) :+ ("upload-offset" -> String.valueOf(bytes.length)), null))
        }
      }
    }

    def system: JMap[String, Object] = om("system" -> om("fetch" -> fetch))
  }

  private def scriptedOpen(ref: SessionRef, s: Scripted, opts: JMap[String, Object] = om(), size: Long = SSIZE,
      sdkopts: JMap[String, Object] = om()): (ProjectNameSDK, SdkEntity) = {
    val sdk = client("http://api.test", opts, merge(sdkopts, s.system))
    (sdk, opened(sdk, ref, size))
  }

  private def answered(): JMap[String, Object] = {
    val json: Supplier[Object] = () => new LinkedHashMap[String, Object]()
    om("status" -> I(200), "statusText" -> "OK", "headers" -> om("content-type" -> "application/json"),
      "body" -> "{}", "json" -> json)
  }

  // A caller's stream that says whether it was let go.
  private final class CallerStream(total: Int) extends InputStream {
    var served = 0
    @volatile var closed = false
    override def read(): Int = {
      val one = new Array[Byte](1)
      if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
    }
    override def read(buf: Array[Byte], off: Int, len: Int): Int = {
      if (closed || total <= served) return -1
      val n = Math.min(len, Math.min(500, total - served))
      java.util.Arrays.fill(buf, off, off + n, (served & 255).toByte)
      served += n
      n
    }
    override def close(): Unit = closed = true
  }

  // A file whose first reader waits for the second, as the reader of a transport
  // that goes on with a request after its answer may.
  private final class Overlapped(val content: Array[Byte]) extends BinarySourceBase("bytes", null) {
    val inside = new CountDownLatch(1)
    private val second = new CountDownLatch(1)
    @volatile var late: Thread = null
    private var opened = 0

    def kind: String = "bytes"

    def size: Long = content.length.toLong

    def replayable: Boolean = true

    def open(ctx: Context): InputStream = openAt(ctx, 0L)

    override def openAt(ctx: Context, offset: Long): InputStream = synchronized {
      opened += 1
      val nth = opened
      new ByteArrayInputStream(content, offset.toInt, content.length - offset.toInt) {
        override def read(buf: Array[Byte], off: Int, len: Int): Int = {
          if (1 == nth) {
            inside.countDown()
            second.await(10, TimeUnit.SECONDS)
          }
          else if (2 == nth) {
            second.countDown()
            late.join(200)
          }
          super.read(buf, off, len)
        }
      }
    }
  }

  // A session the server dropped after its first append, and its token.
  private def droppedToken(ref: SessionRef, s: Scripted, content: Array[Byte]): JMap[String, Object] = {
    val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000), "attempts" -> I(1)))
    refused(send(ent, content))
    Helpers.toMapAny(SCALAPACKAGE.utility.Json.parse(SCALAPACKAGE.utility.struct.Struct.jsonify(stoken(ent))))
  }

  private def tokenOf(ref: SessionRef, extra: (String, Object)*): JMap[String, Object] =
    merge(om("binary$" -> "session", "entity" -> ref.entity, "dialect" -> ref.dialect, "match" -> om("id" -> "s1"),
      "offset" -> I(0), "size" -> I(10)), om(extra*))

  private def sessionCases(): Seq[(String, SessionRef => Unit)] = {
    val out = scala.collection.mutable.ArrayBuffer[(String, SessionRef => Unit)]()
    def add(name: String)(run: SessionRef => Unit): Unit = out += ((name, run))

    add("send() moves the whole source in chunks, with the dialect's own headers") { ref =>
      val sdk = sclientOf(sbase, sessionOpts("chunk" -> I(1000)))
      val ent = opened(sdk, ref, SSIZE)
      val seen = new ArrayList[JMap[String, Object]]()
      check(send(ent, sessionContent(1), null, om("progress" -> ((p: JMap[String, Object]) => seen.add(p)))) eq ent,
        "send did not resolve to the entity")
      same("stored", sessionContent(1), stored(ent))
      same("patches", I(5), I(SPATCHES.size))
      val lastp = SPATCHES.get(SPATCHES.size - 1).headers
      if ("tus" == ref.dialect) same("tus-resumable", "1.0.0", lastp.getOrElse("tus-resumable", null))
      else {
        same("last upload-complete", "?1", lastp.getOrElse("upload-complete", null))
        same("first upload-complete", "?0", SPATCHES.get(0).headers.getOrElse("upload-complete", null))
      }
      same("last count", I(SSIZE), seen.get(seen.size - 1).get("count"))
    }

    add(HELD) { ref =>
      val args = sessionArgs(ref)
      val sent = java.util.Collections.synchronizedList(new ArrayList[Seq[String]]())
      val s = new Scripted(ref)
      val fetch: BiFunction[String, JMap[String, Object], Object] = (url, d) => {
        if ("POST" != d.get("method")) sent.add(carriedArgs(url, d, args))
        s.fetch.apply(url, d)
      }
      val ent = opened(client("http://api.test", sessionOpts("chunk" -> I(2000)),
        om("system" -> om("fetch" -> fetch))), ref, SSIZE)
      ent.matchArgs(merge(Helpers.toMapAny(ent.matchArgs()), namedArgs(args)))
      send(ent, sessionContent(16))
      same("stored", sessionContent(16), s.bytes)
      check(0 < s.patches && 0 < s.reads, "append(s): " + s.patches + ", read(s): " + s.reads)
      same("sent", java.util.Collections.nCopies(s.patches + s.reads, expectedArgs(args)), sent)
    }

    add("a dropped append resumes from the offset the server holds") { ref =>
      if (has("fs")) {
        val file = tmpdir().resolve("up.bin")
        Files.write(file, sessionContent(2))
        val sdk = sclientOf(sbase, sessionOpts("chunk" -> I(2000)))
        val ent = opened(sdk, ref, SSIZE)
        plan("drop")
        send(ent, sdk.binary.path(file.toString))
        same("stored", sessionContent(2), stored(ent))
      }
    }

    add("a stream source that failed after bytes left is spent, never buffered") { ref =>
      if (has("stream")) {
        val sdk = sclientOf(sbase, sessionOpts("chunk" -> I(2000)))
        val ent = opened(sdk, ref, SSIZE)
        plan("drop")
        val src = sdk.binary.stream(chunked(sessionContent(3), 500), SSIZE.toLong)
        same("code", "binary_source_spent", refused(send(ent, src)).code)
        same("reads", I(1), I(SREADS.size))
      }
    }

    add("a 409 moves the append to the offset read after it") { ref =>
      val sdk = sclientOf(sbase, sessionOpts("chunk" -> I(1000)))
      val ent = opened(sdk, ref, SSIZE)
      plan("advance")
      send(ent, sessionContent(4))
      same("stored", sessionContent(4), stored(ent))
      same("reads", I(2), I(SREADS.size))
    }

    add("an expired session is final, with its status") { ref =>
      for (lapse <- Seq("expire", "lapse")) {
        val sdk = sclientOf(sbase)
        val ent = opened(sdk, ref, SSIZE)
        plan(lapse)
        val err = refused(send(ent, sessionContent(5)))
        same(lapse + " code", "binary_session_expired", err.code)
        same(lapse + " status", I(404), I(err.status))
      }
    }

    add("a token resumes the session in another client") { ref =>
      val sdk = sclientOf(sbase, sessionOpts("chunk" -> I(2000), "attempts" -> I(1)))
      val ent = opened(sdk, ref, SSIZE)
      plan("drop")
      refused(send(ent, sessionContent(6)))
      val token = Helpers.toMapAny(SCALAPACKAGE.utility.Json.parse(SCALAPACKAGE.utility.struct.Struct.jsonify(stoken(ent))))
      same("binary$", "session", token.get("binary$"))
      same("entity", ref.entity, token.get("entity"))
      val again = sresume(entity(sclientOf(sbase, sessionOpts("chunk" -> I(2000))), ref.entity), token)
      send(again, sessionContent(6))
      val id = String.valueOf(Helpers.toMapAny(token.get("match")).get("id"))
      same("stored", sessionContent(6), SKEPT.synchronized(SKEPT.get(id).bytes))
    }

    add("a token on the server its operations declare resumes there") { ref =>
      val points = new java.util.ArrayList[JMap[String, Object]]()
      Helpers.toMapAny(prop(prop(Config.sharedConfig().get("entity"), ref.entity), "op")).values()
        .forEach(op => listOf(prop(op, "points")).foreach(point => points.add(Helpers.toMapAny(point))))
      val held = points.toArray(new Array[JMap[String, Object]](0)).toList.map(point =>
        (point, point.put("servers", java.util.List.of(om("url" -> sbase)))))
      try {
        def own() = sclientOf("", sessionOpts("chunk" -> I(2000), "attempts" -> I(1)))
        val ent = opened(own(), ref, SSIZE)
        plan("drop")
        refused(send(ent, sessionContent(10)))
        val token = Helpers.toMapAny(SCALAPACKAGE.utility.Json.parse(SCALAPACKAGE.utility.struct.Struct.jsonify(stoken(ent))))
        check(String.valueOf(token.get("url")).startsWith(sbase), String.valueOf(token))
        send(sresume(entity(own(), ref.entity), token), sessionContent(10))
        val id = String.valueOf(Helpers.toMapAny(token.get("match")).get("id"))
        same("stored", sessionContent(10), SKEPT.synchronized(SKEPT.get(id).bytes))
        val away = new java.util.LinkedHashMap[String, Object](token)
        away.put("url", sother + "/x")
        same("away", "binary_resume_invalid", refused(sresume(entity(own(), ref.entity), away)).code)
      }
      finally held.foreach { case (point, was) => if (was == null) point.remove("servers") else point.put("servers", was) }
    }

    add("a token for another entity, or none, is refused") { ref =>
      val ent = entity(sclientOf(sbase), ref.entity)
      val tokens: Seq[Object] = Seq(null,
        om("binary$" -> "session", "entity" -> "other", "dialect" -> ref.dialect, "match" -> om(), "offset" -> I(0)),
        om("binary$" -> "session", "entity" -> ref.entity, "dialect" -> ref.dialect, "match" -> om("id" -> om()),
          "offset" -> I(0)),
        om("binary$" -> "session", "entity" -> ref.entity, "dialect" -> ref.dialect, "match" -> om(),
          "offset" -> I(-1)))
      for (token <- tokens) same(String.valueOf(token), "binary_resume_invalid", refused(sresume(ent, token)).code)
    }

    add("a session on another origin is refused, and its URL is a secret") { ref =>
      val sdk = sclientOf(sbase)
      plan("elsewhere")
      val ent = opened(sdk, ref, SSIZE)
      plan(null)
      val told = SKEPT.synchronized(SKEPT.get(String.valueOf(Helpers.toMapAny(ent.data()).get("id"))).location)
      check(!masked(sdk, om("told" -> told)).contains(told), told)
      val forms = java.util.List.of(told, told.stripPrefix("http://"), "signature=" + SSIGNED, SSIGNED)
      val hidden = SCALAPACKAGE.utility.struct.Struct.jsonify(java.util.Collections.nCopies(4, "[redacted]"))
      same("created", hidden, masked(sdk, forms))
      same("code", "binary_redirect_refused", refused(send(ent, sessionContent(7))).code)
      val url = String.valueOf(stoken(ent).get("url"))
      check(url.startsWith(sother), url)
      check(!masked(sdk, om("url" -> url)).contains(url), url)
      val later = sclientOf(sbase, om("hosts" -> java.util.List.of("localhost")))
      sresume(entity(later, ref.entity), stoken(ent))
      same("resumed", hidden, masked(later, forms))
    }

    add("write: false refuses before any request") { ref =>
      val ent = opened(sclientOf(sbase, om("write" -> B(false))), ref, SSIZE)
      SPATCHES.clear()
      same("code", "binary_denied", refused(send(ent, sessionContent(8))).code)
      same("patches", I(0), I(SPATCHES.size))
    }

    add("a server's max-append-size bounds each append") { ref =>
      if ("ietf" == ref.dialect) {
        val sdk = sclientOf(sbase, sessionOpts("chunk" -> I(4000)))
        val ent = opened(sdk, ref, SSIZE)
        plan("limit")
        send(ent, sessionContent(9))
        SPATCHES.synchronized(SPATCHES.forEach(p => check(p.length <= 1024, String.valueOf(p.length))))
        same("stored", sessionContent(9), stored(ent))
      }
    }

    add("send() names the dialect's plugin when the SDK lacks it") { ref =>
      if (!has(splugin(ref))) {
        val ent = opened(sclientOf(sbase), ref, SSIZE)
        val err = refused(send(ent, sessionContent(10)))
        same("code", "binary_feature_inactive", err.code)
        check(err.getMessage.contains(splugin(ref) + " plugin"), err.getMessage)
      }
    }

    // What a session server, a token or the caller's own code may not do to a
    // send(): each case scripts the server on system.fetch, so none depends on
    // the listener above or on a clock.

    add("H32: an append answered with an offset past what it sent is refused for good") { ref =>
      val s = new Scripted(ref, onAppend = (t, _, body, _) => {
        t.bytes = t.bytes ++ body
        Said(204, Seq("upload-offset" -> String.valueOf(SSIZE)), null)
      })
      val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
      conflicted(send(ent, sessionContent(11)), "offset past the bytes sent")
      same("patches", I(1), I(s.patches))
      same("held", I(1000), I(s.bytes.length))
    }

    add("H32: an offset read past the size is refused before any append") { ref =>
      val s = new Scripted(ref, onRead = t => Said(200, Seq("upload-offset" -> "999999"),
        "{\"id\":\"s1\",\"size\":" + t.size + ",\"offset\":999999}"))
      val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
      conflicted(send(ent, sessionContent(12)), "read past the size")
      same("patches", I(0), I(s.patches))
    }

    add("H32: an offset that does not fit a safe integer is refused, read or answered") { ref =>
      val huge = "99999999999999999999"
      val read = new Scripted(ref, onRead = t => Said(200, Seq("upload-offset" -> huge),
        "{\"id\":\"s1\",\"size\":" + t.size + "}"))
      val (_, first) = scriptedOpen(ref, read)
      conflicted(send(first, sessionContent(13)), "read")
      same("read patches", I(0), I(read.patches))
      val answeredBy = new Scripted(ref, onAppend = (_, _, _, _) => Said(204, Seq("upload-offset" -> huge), null))
      val (_, second) = scriptedOpen(ref, answeredBy, sessionOpts("chunk" -> I(1000)))
      val err = conflicted(send(second, sessionContent(13)), "answered")
      check(err.getMessage.contains("safe integer"), err.getMessage)
      same("answered patches", I(1), I(answeredBy.patches))
    }

    add("H32: a 409 is judged by the offset read after it, never by its own header") { ref =>
      val s = new Scripted(ref, onAppend = (_, _, _, _) => Said(409, Seq("upload-offset" -> String.valueOf(SSIZE)), null))
      val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000), "attempts" -> I(3)))
      refused(send(ent, sessionContent(14)))
      same("held", I(0), I(s.bytes.length))
      same("patches", I(3), I(s.patches))
      same("reads", I(3), I(s.reads))
    }

    add("H32: an append answered without the offset it reached is refused") { ref =>
      val s = new Scripted(ref, onAppend = (t, _, body, _) => {
        t.bytes = t.bytes ++ body
        Said(204, Nil, null)
      })
      val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
      val err = conflicted(send(ent, sessionContent(15)), "no offset")
      check(err.getMessage.contains("without the offset"), err.getMessage)
      same("patches", I(1), I(s.patches))
    }

    add("H32: an offset short of what was sent is continued from") { ref =>
      val s = new Scripted(ref, onAppend = (t, offset, body, last) => {
        if (offset != t.bytes.length) null
        else {
          t.bytes = t.bytes ++ (if (body.length <= 100) body else body.take(body.length - 100))
          t.complete = t.bytes.length == t.size && (t.tus || last)
          Said(204, t.done(t.complete) :+ ("upload-offset" -> String.valueOf(t.bytes.length)), null)
        }
      })
      val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
      send(ent, sessionContent(16))
      same("held", sessionContent(16), s.bytes)
    }

    add("bytes that a transport reads after its answer leave the digest of the session as it is") { ref =>
      val s = new Scripted(ref)
      val source = new Overlapped(sessionContent(18))
      val fetch: BiFunction[String, JMap[String, Object], Object] = (url, d) =>
        if ("PATCH" != String.valueOf(d.get("method")).toUpperCase(java.util.Locale.ROOT) || source.late != null) {
          s.fetch(url, d)
        }
        else {
          val body = d.get("body").asInstanceOf[InputStream]
          val late = new Thread(() => { try body.readAllBytes() finally body.close(); () })
          late.setUncaughtExceptionHandler((_, _) => ())
          source.late = late
          late.start()
          check(source.inside.await(10, TimeUnit.SECONDS), "the body was not read")
          s.bytes = source.content.take(300)
          s.say(Said(500, null, null))
        }
      val sdk = client("http://api.test", sessionOpts("chunk" -> I(1000)), om("system" -> om("fetch" -> fetch)))
      val ent = opened(sdk, ref, SSIZE)
      send(ent, source)
      same("held", source.content, s.bytes)
      same("sha256", sha256Of(source.content), stoken(ent).get("sha256"))
    }

    add("H32: an append the server takes no bytes of is a failure") { ref =>
      val s = new Scripted(ref, onAppend = (t, _, _, _) =>
        if (20 < t.patches) Said(410, null, "{}")
        else Said(204, t.done(false) :+ ("upload-offset" -> String.valueOf(t.bytes.length)), null))
      val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000), "attempts" -> I(3)))
      conflicted(send(ent, sessionContent(17)), "no advance")
      same("patches", I(3), I(s.patches))
    }

    add("H32: an empty source completes the session the dialect's way") { ref =>
      for (streamed <- if (has("stream")) Seq(false, true) else Seq(false)) {
        val s = new Scripted(ref)
        val (sdk, ent) = scriptedOpen(ref, s, om(), 0L)
        val source = if (streamed) sdk.binary.stream(Iterator.empty[Array[Byte]], 0L) else Array.emptyByteArray
        check(send(ent, source) eq ent, "send did not resolve to the entity")
        same("puts", if ("ietf" == ref.dialect) java.util.List.of("?1") else java.util.List.of(), s.puts)
        check(s.complete, "the server does not hold the upload complete")
      }
    }

    if (has("stream")) {
      add("a stream that declares no bytes and gives some is refused by send()") { ref =>
        val s = new Scripted(ref)
        val (sdk, ent) = scriptedOpen(ref, s, om(), 0L)
        val e = refused(send(ent, sdk.binary.stream(Iterator(B8("abc")), 0L)))
        same("code", "binary_source_refused", e.code)
        same("patches", I(0), I(s.patches))
      }

      add("a send given up on as its stream stalls ends at once") { ref =>
        val (sdk, ent) = scriptedOpen(ref, new Scripted(ref), om(), 0L)
        endsAtOnce((in, signal) => send(ent, sdk.binary.stream(in, 0L), null, signal))
      }
    }

    add("H32: the IETF upload ends only when the server says it is complete") { ref =>
      if ("ietf" == ref.dialect) {
        val unconfirmed = new Scripted(ref, onAppend = (t, offset, body, last) =>
          if (offset != t.bytes.length) null
          else {
            t.bytes = t.bytes ++ body
            Said(204, Seq("upload-offset" -> String.valueOf(t.bytes.length)) ++
              (if (last) Seq("upload-complete" -> "?0") else Nil), null)
          })
        val (_, first) = scriptedOpen(ref, unconfirmed, sessionOpts("chunk" -> I(1000)))
        conflicted(send(first, sessionContent(18)), "unconfirmed")
        same("reads", I(2), I(unconfirmed.reads))

        val confirmed = new Scripted(ref, onAppend = (t, offset, body, last) =>
          if (offset != t.bytes.length) null
          else {
            t.bytes = t.bytes ++ body
            t.complete = last
            if (last) Said(200, Seq("upload-complete" -> "?1"), "{\"id\":\"s1\"}")
            else Said(204, Seq("upload-offset" -> String.valueOf(t.bytes.length)), null)
          })
        val (_, second) = scriptedOpen(ref, confirmed, sessionOpts("chunk" -> I(1000)))
        check(send(second, sessionContent(18)) eq second, "send did not resolve to the entity")
        same("held", sessionContent(18), confirmed.bytes)
      }
    }

    add("H32: an IETF append answered with Upload-Complete alone took all it was sent") { ref =>
      if ("ietf" == ref.dialect) {
        val s = new Scripted(ref, onAppend = (t, offset, body, last) =>
          if (offset != t.bytes.length) null
          else {
            t.bytes = t.bytes ++ body
            t.complete = last
            Said(204, t.done(last), null)
          })
        val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
        check(send(ent, sessionContent(18)) eq ent, "send did not resolve to the entity")
        same("held", sessionContent(18), s.bytes)
        same("patches", I(5), I(s.patches))
        same("reads", I(1), I(s.reads))
      }
    }

    add("H32: an IETF upload whose target refuses it is over") { ref =>
      if ("ietf" == ref.dialect) {
        for ((status, nth) <- Seq((403, 1), (422, 5))) {
          val s = new Scripted(ref, onAppend = (t, _, body, _) =>
            if (nth != t.patches) null
            else {
              t.bytes = t.bytes ++ body
              t.complete = true
              Said(status, t.done(true), "{\"message\":\"refused\"}")
            })
          val (sdk, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
          same("status", I(status), I(refused(send(ent, sessionContent(18))).status))
          val again = conflicted(send(ent, sessionContent(18)), "sent again")
          check(again.getMessage.contains("ended with HTTP " + status), again.getMessage)
          same("patches", I(nth), I(s.patches))
          same("reads", I(1), I(s.reads))
          val token = Helpers.toMapAny(SCALAPACKAGE.utility.Json.parse(SCALAPACKAGE.utility.struct.Struct.jsonify(stoken(ent))))
          same("refused", I(status), I(num(token.get("refused")).toInt))
          same("resumed", "binary_resume_invalid", refused(sresume(entity(sdk, ref.entity), token)).code)
        }
      }
    }

    add("H32: an IETF upload that is complete before its last byte is refused") { ref =>
      if ("ietf" == ref.dialect) {
        def early(patches: Int, s: Scripted): Unit = {
          val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
          val err = conflicted(send(ent, sessionContent(18)), "complete early")
          check(err.getMessage.contains("before its last byte"), err.getMessage)
          same("patches", I(patches), I(s.patches))
          same("reads", I(1), I(s.reads))
        }
        for (stated <- Seq(Seq("upload-offset" -> "1000"), Nil)) {
          early(1, new Scripted(ref, onAppend = (t, _, _, _) => Said(204, t.done(true) ++ stated, null)))
        }
        early(0, new Scripted(ref, onRead = t => Said(200, t.done(true) :+ ("upload-offset" -> "1000"),
          "{\"id\":\"s1\",\"size\":" + t.size + ",\"offset\":1000}")))
      }
    }

    add("H32: a parameter on a header of the IETF dialect changes nothing") { ref =>
      if ("ietf" == ref.dialect) {
        def stated(t: Scripted): Seq[(String, String)] = Seq(
          "upload-offset" -> (String.valueOf(t.bytes.length) + ";a=1"),
          "upload-length" -> (String.valueOf(t.size) + ";a"),
          "upload-complete" -> ((if (t.complete) "?1" else "?0") + ";a=\"b;c\""),
          "upload-limit" -> "max-size=9000;a, max-append-size=2000;a=\"b\"")
        val s = new Scripted(ref,
          onRead = t => Said(200, stated(t), "{\"id\":\"s1\",\"offset\":" + t.bytes.length + "}"),
          onAppend = (t, offset, body, last) =>
            if (offset != t.bytes.length) null
            else {
              t.bytes = t.bytes ++ body
              t.complete = last
              Said(204, stated(t), null)
            })
        val (_, ent) = scriptedOpen(ref, s)
        check(send(ent, sessionContent(18)) eq ent, "send did not resolve to the entity")
        same("held", sessionContent(18), s.bytes)
        same("patches", I(3), I(s.patches))
        same("reads", I(1), I(s.reads))
      }
    }

    add("H33: a server that rewinds after every success fails within attempts") { ref =>
      val s = new Scripted(ref, onAppend = (t, offset, body, _) =>
        if (50 < t.patches) null
        else if (0 != offset) {
          t.bytes = Array.emptyByteArray
          Said(409, Seq("upload-offset" -> "0"), null)
        }
        else {
          t.bytes = body.clone()
          Said(204, t.done(false) :+ ("upload-offset" -> String.valueOf(t.bytes.length)), null)
        })
      val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000), "attempts" -> I(3)))
      conflicted(send(ent, sessionContent(19)), "rewinds")
      check(s.patches <= 6, "appends sent: " + s.patches)
    }

    add("H22: a progress callback that throws, or fails with a coded error, changes nothing in send()") { ref =>
      val kinds = Seq("bytes") ++ (if (has("stream")) Seq("stream") else Nil)
      val thrown: Seq[RuntimeException] = Seq(new IllegalStateException("caller bug"),
        new SdkError("caller_bug", "caller bug", null))
      for (kind <- kinds; fails <- thrown) {
        val s = new Scripted(ref)
        val (sdk, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
        val src: Object = if ("bytes" == kind) sessionContent(20)
          else sdk.binary.stream(chunked(sessionContent(20), 500), SSIZE.toLong)
        var calls = 0
        val progress = (_: JMap[String, Object]) => { calls += 1; throw fails }
        check(send(ent, src, null, om("progress" -> progress)) eq ent, kind + ": send did not resolve to the entity")
        same(kind + " held", sessionContent(20), s.bytes)
        same(kind + " reads", I(1), I(s.reads))
        check(0 < calls, kind + ": the callback was not called")
      }
    }

    add("H22: a progress callback that throws does not cut a put()'s body") { ref =>
      if ((ref eq SESSIONS.head) && writers.nonEmpty) {
        val content = Array.fill[Byte](70000)(7)
        val file = tmpdir().resolve("up.bin")
        Files.write(file, content)
        val kinds = (if (has("stream")) Seq("stream") else Nil) ++ (if (has("fs")) Seq("path") else Nil)
        for (kind <- kinds) {
          val arrived = java.util.Collections.synchronizedList(new ArrayList[Integer]())
          val fetch: BiFunction[String, JMap[String, Object], Object] = (_, d) => {
            arrived.add(I(drain(d.get("body")).length).asInstanceOf[Integer])
            answered()
          }
          val sdk = client("http://api.test", om(), om("system" -> om("fetch" -> fetch)))
          val (ent, h) = handle(sdk, writers.head)
          val src: Object = if ("stream" == kind) sdk.binary.stream(chunked(content, 7000), content.length.toLong)
            else sdk.binary.path(file.toString)
          val progress = (_: JMap[String, Object]) => throw new IllegalStateException("caller bug")
          check(call(h, "put", src, null, om("progress" -> progress)) eq ent, kind + ": put did not resolve to the entity")
          same(kind + " arrived", java.util.List.of(I(content.length)), arrived)
        }
      }
    }

    add("H35: send() lets the caller's stream go, whatever the end") { ref =>
      if (has("stream")) {
        for (status <- Seq(410, 413)) {
          val s = new Scripted(ref, onAppend = (_, _, _, _) => Said(status, null, "{}"))
          val (sdk, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
          val caller = new CallerStream(SSIZE)
          refused(send(ent, sdk.binary.stream(caller, SSIZE.toLong)))
          check(caller.closed, status + ": the caller's stream was kept")
        }
        val unread = new Scripted(ref, onRead = _ => Said(410, null, "{}"))
        val (esdk, early) = scriptedOpen(ref, unread)
        val first = new CallerStream(SSIZE)
        same("code", "binary_session_expired", refused(send(early, esdk.binary.stream(first, SSIZE.toLong))).code)
        check(first.closed, "the unread stream was kept")

        val s = new Scripted(ref)
        val (sdk, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)), 3000L)
        val longer = new CallerStream(SSIZE)
        check(send(ent, sdk.binary.stream(longer), om("size" -> I(3000))) eq ent, "send did not resolve to the entity")
        same("held", I(3000), I(s.bytes.length))
        check(longer.closed, "the longer stream was kept after the send")
      }
    }

    add("H36: a resumed session refuses a source of another size") { ref =>
      val s = new Scripted(ref, onAppend = (t, _, _, _) => if (2 == t.patches) Said(500, null, "{}") else null)
      val token = droppedToken(ref, s, sessionContent(21))
      same("offset", I(1000), token.get("offset"))
      val again = entity(client("http://api.test", om(), s.system), ref.entity)
      val patches = s.patches
      val bigger = sessionContent(21) ++ sessionContent(21)
      same("bigger", "binary_resume_invalid", refused(send(sresume(again, token), bigger)).code)
      same("size option", "binary_resume_invalid",
        refused(send(sresume(again, token), sessionContent(21), om("size" -> I(6000)))).code)
      same("patches", I(patches), I(s.patches))

      val fresh = new Scripted(ref)
      val (_, ent) = scriptedOpen(ref, fresh)
      same("fresh", "binary_source_refused", refused(send(ent, sessionContent(21), om("size" -> I(6000)))).code)
      val told = new Scripted(ref, onRead = t => Said(200, Seq("upload-offset" -> "0", "upload-length" -> "6000"),
        "{\"id\":\"s1\",\"size\":" + t.size + ",\"offset\":0}"))
      val (_, opened2) = scriptedOpen(ref, told)
      same("told", "binary_source_refused", refused(send(opened2, sessionContent(21))).code)
      same("fresh patches", I(0), I(fresh.patches + told.patches))
    }

    add("H36: a resumed session refuses a source of other content, and takes its own") { ref =>
      val s = new Scripted(ref, onAppend = (t, _, _, _) => if (2 == t.patches) Said(500, null, "{}") else null)
      val token = droppedToken(ref, s, sessionContent(22))
      same("sha256", sha256Of(sessionContent(22).take(1000)), token.get("sha256"))
      val again = entity(client("http://api.test", sessionOpts("chunk" -> I(1000)), s.system), ref.entity)
      val patches = s.patches
      same("other", "binary_resume_invalid", refused(send(sresume(again, token), sessionContent(23))).code)
      same("patches", I(patches), I(s.patches))
      val resumed = sresume(again, token)
      check(send(resumed, sessionContent(22)) eq resumed, "send did not resolve to the entity")
      same("held", sessionContent(22), s.bytes)
      same("next sha256", sha256Of(sessionContent(22)), stoken(resumed).get("sha256"))
    }

    add("H39: a token naming credentials, another scheme or an unlisted origin is refused") { ref =>
      val ent = entity(client("http://api.test", om("hosts" -> java.util.List.of("cdn.test"))), ref.entity)
      val extras: Seq[(String, Object)] = Seq(
        "url" -> "http://user:pw@api.test/upload/s1",
        "url" -> "ftp://api.test/upload/s1",
        "url" -> "ftp://cdn.test/upload/s1",
        "url" -> "javascript:alert(1)",
        "url" -> "http://elsewhere.test/upload/s1",
        "offset" -> I(11),
        "sha256" -> "not a digest")
      for (extra <- extras) {
        same(String.valueOf(extra), "binary_resume_invalid", refused(sresume(ent, tokenOf(ref, extra))).code)
      }
      for (url <- Seq("http://api.test/upload/s1", "https://cdn.test/upload/s1")) {
        same("taken", url, stoken(sresume(ent, tokenOf(ref, "url" -> url))).get("url"))
      }
    }

    add("H39: a session whose Location is a query alone keeps the path of its create") { ref =>
      val s = new Scripted(ref)
      s.location = "?upload_id=s1"
      val (_, ent) = scriptedOpen(ref, s)
      same("url", s.asked.takeWhile(_ != '?') + s.location, stoken(ent).get("url"))
    }

    add("H39: resume() makes the token's URL and record a secret of the client") { ref =>
      val sdk = client("http://api.test")
      val url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9"
      val id = "CAPID-o9i8u7y6t5"
      sresume(entity(sdk, ref.entity), om("binary$" -> "session", "entity" -> ref.entity, "dialect" -> ref.dialect,
        "match" -> om("id" -> id), "offset" -> I(0), "url" -> url))
      val seen = masked(sdk, om("url" -> url, "id" -> id))
      check(!(seen.contains("CAPSIG") || seen.contains(id)), seen)
    }

    add("H39: an append limit below the floor is refused; a limit of zero is none") { ref =>
      if ("ietf" == ref.dialect) {
        for (limit <- Seq("500", "0")) {
          val s = new Scripted(ref, onRead = t => Said(200, t.done(t.complete) ++
            Seq("upload-offset" -> String.valueOf(t.bytes.length), "upload-limit" -> ("max-append-size=" + limit)),
            t.record()))
          val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(1000)))
          if ("500" == limit) {
            val err = conflicted(send(ent, sessionContent(24)), "limit")
            check(err.getMessage.contains("500"), err.getMessage)
          }
          else send(ent, sessionContent(24))
          same("max-append-size=" + limit, I(if ("500" == limit) 0 else 5), I(s.patches))
        }
      }
    }

    add("a chunk option of 0 takes the default chunk") { ref =>
      val s = new Scripted(ref)
      val (_, ent) = scriptedOpen(ref, s, sessionOpts("chunk" -> I(0)))
      send(ent, sessionContent(25))
      same("patches", I(1), I(s.patches))
      same("held", sessionContent(25), s.bytes)
    }

    add("a source in a field the operation does not declare binary is refused, unsent") { ref =>
      val s = new Scripted(ref)
      val sdk = client("http://api.test", om(), s.system)
      val err = refused(entity(sdk, ref.entity).create(om("size" -> I(5), "note" -> sdk.binary.bytes("x")), null))
      same("code", "binary_source_refused", err.code)
      same("size", I(0), java.lang.Long.valueOf(s.size))
    }

    add("a source that changes, says more than it has, or is spent is refused") { ref =>
      if ((ref eq SESSIONS.head) && writers.nonEmpty) {
        val calls = java.util.Collections.synchronizedList(new ArrayList[Integer]())
        val fetch: BiFunction[String, JMap[String, Object], Object] = (_, d) => {
          calls.add(I(drain(d.get("body")).length).asInstanceOf[Integer])
          answered()
        }
        val sdk = client("http://api.test", om(), om("system" -> om("fetch" -> fetch)))
        val write = writers.head
        if (has("stream")) {
          val more = sdk.binary.stream(Iterator(new Array[Byte](4000)), 3000L)
          val err = refused(call(handle(sdk, write)._2, "put", more, null, null))
          same("code", "binary_source_refused", err.code)
          check(err.getMessage.contains("more than the 3000 bytes"), err.getMessage)

          calls.clear()
          val once = sdk.binary.stream(Iterator(new Array[Byte](100)), 100L)
          call(handle(sdk, write)._2, "put", once, null, null)
          same("spent", "binary_source_spent", refused(call(handle(sdk, write)._2, "put", once, null, null)).code)
          same("calls", java.util.List.of(I(100)), calls)
        }
        if (has("fs")) {
          val file = tmpdir().resolve("grows.bin")
          Files.write(file, new Array[Byte](3000))
          val named = sdk.binary.path(file.toString)
          Files.write(file, new Array[Byte](10), java.nio.file.StandardOpenOption.APPEND)
          val err = refused(call(handle(sdk, write)._2, "put", named, null, null))
          same("code", "binary_source_refused", err.code)
          check(err.getMessage.contains("changed size"), err.getMessage)
        }
      }
    }

    out.toSeq
  }

  // Every case for every session entity; a case for the dialect's absent
  // plugin runs only where it is absent, every other only where it is there.
  private def sessionBlock(): Seq[(String, Script => Unit)] =
    for {
      ref <- SESSIONS
      (name, run) <- sessionCases()
      if name.startsWith("send() names") != has(splugin(ref)) && (HELD != name || sessionArgs(ref).nonEmpty)
    } yield (ref.entity + " (" + ref.dialect + "): " + name, (_: Script) => {
      slisten()
      plan(null)
      SPATCHES.clear()
      SREADS.clear()
      run(ref)
    })

  private def runBlock(label: String, cases: Seq[(String, Script => Unit)]): (Int, Int) = {
    var failed = 0
    for ((name, run) <- cases) {
      try { run(new Script()); println("ok " + name) }
      catch { case e: Throwable => failed += 1; println("FAILED " + name + ": " + unwrapped(e)) }
    }
    println(label + " " + cases.size + " case(s), " + failed + " failed")
    (cases.size, failed)
  }

  def main(args: Array[String]): Unit = {
    Runtime.getRuntime.addShutdownHook(new Thread(() => removeAll()))
    val (read, write, multipart) = slots()
    // An SDK need not declare a binary slot; the binary lanes require the
    // counted lines, so a skip there still fails them.
    val noSlot = read.isEmpty && write.isEmpty && multipart.isEmpty
    if (noSlot && SESSIONS.isEmpty) {
      println("binary: skipped, this SDK declares no binary slot")
      for (block <- Seq("", "store ", "arguments ", "resume ", "session ", "hardening ", "transport "))
        println("binary: " + block + "ran 0 case(s), 0 failed")
      return
    }
    // A block this SDK lacks the means for says so, before its counted line.
    val any = if (noSlot) "this SDK declares no binary slot, only upload sessions" else null
    val unread = if (read.isEmpty) "this SDK declares no binary slot to read" else null
    def lacking(block: String, why: String): Unit = if (why != null) println("binary: " + block + "skipped, " + why)
    writers = write
    readers = read

    val store = storeCases(read) ++ (if (read.isEmpty) Nil else multipart.flatMap(storePartCases))
    val storeFailures = new ArrayList[String]()
    for ((name, run) <- store) {
      try { run(); println("ok " + name) }
      catch { case e: Throwable => storeFailures.add(name + ": " + unwrapped(e)) }
    }
    storeFailures.forEach(f => println("FAILED " + f))
    lacking("store ", unread)
    println("binary: store ran " + store.size + " case(s), " + storeFailures.size() + " failed")
    val all = read.flatMap(readCases) ++ write.flatMap(writeCases) ++ multipart.flatMap(multipartCases)
    val failures = new ArrayList[String]()
    var ran = 0

    val net = new Net()
    net.points = read ++ write
    try {
      for (kase <- all) {
        ran += 1
        net.reset()
        try {
          kase.run(net)
          println("ok " + kase.name)
        }
        catch { case e: Throwable => failures.add(kase.name + ": " + unwrapped(e)) }
      }
    }
    finally net.stop()

    failures.forEach(f => println("FAILED " + f))
    lacking("", any)
    println("binary: ran " + ran + " case(s), " + failures.size() + " failed")
    if (all.isEmpty && !noSlot) println("FAILED this SDK has no binary slot to drive")

    val argued = (read ++ write).flatMap(slot => argumentCases(slot))
    lacking("arguments ", if (argued.nonEmpty) null
      else "this SDK declares no binary slot that takes an argument outside its path")
    val (_, afailed) = try runBlock("binary: arguments ran", argued) finally removeAll()

    val hardening = hardeningCases(read.headOption, write.headOption, multipart.headOption) ++
      resumeHardening(read.headOption)
    if (hardening.isEmpty && !noSlot) println("FAILED this SDK has a binary slot to harden: none was found")
    lacking("hardening ", any)
    val (hran, hfailed) = try runBlock("binary: hardening ran", hardening) finally removeAll()
    val transport = transportCases(read.headOption, write.headOption, multipart.headOption,
      write.find(!LinkSupport.linked(_)))
    if (transport.isEmpty && !noSlot) println("FAILED this SDK has a binary slot to send over the wire: none was found")
    lacking("transport ", any)
    val (tran, tfailed) = try runBlock("binary: transport ran", transport) finally removeAll()
    val resumeNet = new ResumeNet(read.headOption.map(mediaOf).getOrElse("application/octet-stream"))
    val resumes = resumeCases(read.headOption, resumeNet).map { case (name, run) =>
      (name, (sc: Script) => { resumeNet.reset(); run(sc) })
    }
    if (resumes.isEmpty && read.nonEmpty && has("fs")) println("FAILED this SDK has a save() to resume: no case was built")
    lacking("resume ", unread)
    val (rran, rfailed) = try runBlock("binary: resume ran", resumes) finally { removeAll(); resumeNet.stop() }
    val (_, sfailed) =
      if (SESSIONS.isEmpty) {
        lacking("session ", "this SDK declares no upload session")
        runBlock("binary: session ran", Nil)
      }
      else try runBlock("binary: session ran", sessionBlock()) finally { removeAll(); sstop() }

    if ((all.isEmpty && !noSlot) || (store.isEmpty && read.nonEmpty) || 0 < failures.size() ||
        0 < storeFailures.size() || 0 < afailed || (0 == hran && !noSlot) || 0 < hfailed || (0 == tran && !noSlot) ||
        0 < tfailed || 0 < rfailed || 0 < sfailed || (0 == rran && read.nonEmpty && has("fs"))) System.exit(1)
  }
}
