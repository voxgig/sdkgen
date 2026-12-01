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

import java.io.{ByteArrayInputStream, ByteArrayOutputStream, InputStream}
import java.lang.reflect.InvocationTargetException
import java.net.{InetSocketAddress, URI, URLEncoder}
import java.net.http.{HttpClient, HttpRequest, HttpResponse}
import java.nio.charset.StandardCharsets
import java.nio.file.{Files, Path}
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest
import java.util.{ArrayList, Base64, LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.{CountDownLatch, Executors, TimeUnit}
import java.util.function.{BiFunction, Supplier}
import java.util.zip.GZIPOutputStream

import com.sun.net.httpserver.{HttpExchange, HttpServer}

import SCALAPACKAGE.core.{Config, Helpers, ProjectNameSDK, SdkEntity, SdkError}
import SCALAPACKAGE.feature.BinaryPlugin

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

  private def has(plugin: String): Boolean = PLUGINS.contains(plugin)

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
        ex.getRequestHeaders.forEach((k, v) => headers.put(k.toLowerCase, String.join(", ", v)))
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
      ex.getRequestHeaders.forEach((k, v) => headers.put(k.toLowerCase, String.join(", ", v)))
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
        val zipped = new ByteArrayOutputStream()
        val gz = new GZIPOutputStream(zipped)
        gz.write(body)
        gz.close()
        out.set("Content-Encoding", "gzip")
        ex.sendResponseHeaders(200, zipped.size().toLong)
        ex.getResponseBody.write(zipped.toByteArray)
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

  private def sha(alg: String, body: Array[Byte]): String =
    alg + "=:" + Base64.getEncoder.encodeToString(
      MessageDigest.getInstance(alg.toUpperCase).digest(body)) + ":"

  private def unwrapped(err: Throwable): Throwable = err match {
    case e: InvocationTargetException if e.getCause != null => unwrapped(e.getCause)
    case e => e
  }

  private def refused(what: => Any): SdkError =
    try { what; throw new AssertionError("expected a refusal") }
    catch {
      case e: AssertionError => throw e
      case e: Throwable => unwrapped(e) match {
        case se: SdkError => se
        case other => throw new AssertionError("expected an SDK error, got " + other, other)
      }
    }

  private def code(what: => Any): String = refused(what).code

  private def tmpdir(): Path = Files.createTempDirectory("binary-test-")

  private def listing(dir: Path): Seq[String] = {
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

  private def params(point: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    listOf(point.get("parts")).foreach {
      case s: String if s.startsWith("{") && s.endsWith("}") => out.put(s.substring(1, s.length - 1), "p1")
      case _ =>
    }
    out
  }

  private def select(slot: String): JMap[String, Object] = if ("" == slot) om() else om("$action" -> slot)

  private def merge(maps: JMap[String, Object]*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    maps.foreach(m.putAll)
    m
  }

  // The entity accessor of the client, by entity name.
  private def entity(client: ProjectNameSDK, ename: String): SdkEntity =
    classOf[ProjectNameSDK].getMethods.toSeq
      .filter(m => classOf[SdkEntity].isAssignableFrom(m.getReturnType) && 1 == m.getParameterCount)
      .map(m => m.invoke(client, Seq[Object](null)*).asInstanceOf[SdkEntity])
      .find(e => e != null && e.getName() == ename)
      .getOrElse(throw new IllegalStateException("no accessor for " + ename))

  // The slots: an action's (or the entity's own) raw binary load, and its raw
  // binary upload by update, patch or create.
  private def slots(): (Seq[Slot], Seq[Slot], Seq[Slot]) = {
    val read = scala.collection.mutable.ArrayBuffer[Slot]()
    val write = scala.collection.mutable.ArrayBuffer[Slot]()
    val multipart = scala.collection.mutable.ArrayBuffer[Slot]()
    val entities = Helpers.toMapAny(Config.sharedConfig().get("entity"))
    if (entities == null) return (Nil, Nil, Nil)
    for (ename <- entities.keySet().toArray(Array.empty[String]).sorted) {
      val ops = Helpers.toMapAny(Helpers.toMapAny(entities.get(ename)).get("op"))
      val opnames = if (ops == null) Array.empty[String] else ops.keySet().toArray(Array.empty[String]).sorted
      for (opname <- opnames; p <- listOf(Helpers.toMapAny(ops.get(opname)).get("points"))) {
        val point = Helpers.toMapAny(p)
        val action = Helpers.toMapAny(point.get("select")) match {
          case null => ""
          case sel => sel.get("$action") match { case s: String => s; case _ => "" }
        }
        val one = Slot(ename, action, opname, point)
        val rs = Helpers.toMapAny(point.get("response"))
        val rb = Helpers.toMapAny(point.get("body"))
        if ("load" == opname && rs != null && "raw" == rs.get("kind") && java.lang.Boolean.TRUE == rs.get("binary")) {
          read += one
        }
        if (Seq("update", "patch", "create").contains(opname) && rb != null && "raw" == rb.get("kind") &&
            java.lang.Boolean.TRUE == rb.get("binary") &&
            !write.exists(w => w.entity == ename && w.slot == action)) {
          write += one
        }
        if (Seq("create", "update", "patch").contains(opname) && rb != null && "multipart" == rb.get("kind") &&
            listOf(rb.get("fields")).exists(f => java.lang.Boolean.TRUE == prop(f, "binary"))) {
          multipart += one
        }
      }
    }
    (read.toSeq, write.toSeq, multipart.toSeq)
  }

  private def prop(v: Object, key: String): Object = Helpers.toMapAny(v) match {
    case null => null
    case m => m.get(key)
  }

  private def client(base: String, opts: JMap[String, Object] = om(), sdkopts: JMap[String, Object] = om()): ProjectNameSDK = {
    val binary = merge(om("active" -> B(true)), opts)
    new ProjectNameSDK(merge(om("base" -> base), sdkopts, om("feature" -> om("binary" -> binary))))
  }

  // An entity of the slot addressed at its path parameters, and its handle.
  private def handle(sdk: ProjectNameSDK, slot: Slot): (SdkEntity, Object) = {
    val ent = entity(sdk, slot.entity)
    ent.data(params(slot.point))
    ent.matchArgs(params(slot.point))
    val binary = ent.getClass.getMethods.find(_.getName == "binary")
      .getOrElse(throw new IllegalStateException(slot.entity + " has no binary()"))
    val h = binary.invoke(ent, (if (0 == binary.getParameterCount) Seq[Object]() else Seq[Object](slot.slot))*)
    (ent, h)
  }

  private def call(target: Object, method: String, args: Object*): Object = {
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
      case hm => hm.forEach((k, v) => if (!Seq("content-length", "host", "connection").contains(k.toLowerCase))
        req.setHeader(k, String.valueOf(v)))
    }
    val res = HttpClient.newHttpClient().send(req.build(), HttpResponse.BodyHandlers.ofByteArray())
    val headers = new LinkedHashMap[String, Object]()
    res.headers().map().forEach((k, v) => headers.put(k.toLowerCase, String.join(", ", v)))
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

    add("past maxBuffer is refused in memory") { net =>
      val (_, h) = handle(client(net.base, om(), om("maxBuffer" -> I(100))), slot)
      same("code", "binary_too_large", code(bytes(h)))
    }

    add("past maxBuffer with no declared length is refused as it arrives") { net =>
      net.fault = "chunked"
      val (_, h) = handle(client(net.base, om(), om("maxBuffer" -> I(100))), slot)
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

    add("requireDigest refuses a file with no digest") { net =>
      net.fault = "nodigest"
      val (_, h) = handle(client(net.base, om("requireDigest" -> B(true))), slot)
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
      val sdk = new ProjectNameSDK(om("base" -> net.base, "headers" -> om("authorization" -> "Bearer CRED-z7x1"),
        "feature" -> om("binary" -> om("active" -> B(true)))))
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
        if (Files.getFileStore(dir).supportsFileAttributeView("posix")) {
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

      add("an undeclared length past maxBytes fails, and leaves no partial file") { net =>
        net.fault = "chunked"
        val dir = tmpdir()
        val (_, h) = handle(client(net.base, om("maxBytes" -> I(100))), slot)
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

      add("G3 a source that breaks mid-send fails with its own error") { net =>
        val sdk = client(net.base, om("idle" -> I(5000), "connect" -> I(5000)))
        val (_, h) = handle(sdk, slot)
        val broken = Iterator.tabulate(3) { i =>
          if (0 == i) new Array[Byte](65536) else throw new RuntimeException("the source broke mid-send")
        }
        val err = try { call(h, "put", sdk.binary.stream(broken), null, null); null } catch { case e: Throwable => unwrapped(e) }
        check(err != null && String.valueOf(err.getMessage).contains("the source broke mid-send"), String.valueOf(err))
      }

      add("G5 a stream source moves past maxBuffer") { net =>
        val sdk = client(net.base, om(), om("maxBuffer" -> I(1024)))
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
    if (!has("fs") && !has("stream")) return Nil
    val label = slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val rb = Helpers.toMapAny(slot.point.get("body"))
    val field = listOf(rb.get("fields")).find(f => java.lang.Boolean.TRUE == prop(f, "binary"))
      .map(f => prop(f, "name").asInstanceOf[String]).get
    val content = ("part\u0000\u00ff" + label).getBytes(Latin1)
    Seq(BinaryCase(label + ": a multipart body streams its file part", net => {
      val sdk = client(net.base)
      val src =
        if (has("fs")) {
          val file = tmpdir().resolve("part.bin")
          Files.write(file, content)
          sdk.binary.path(file.toString, null, "application/octet-stream")
        }
        else sdk.binary.stream(Iterator(content), -1L, "part.bin")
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

  // The binary feature against the test feature's byte store, offline.
  private def storeCases(read: Seq[Slot]): Seq[(String, () => Unit)] = read.flatMap { slot =>
    val label = "store " + slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val media = Helpers.toMapAny(slot.point.get("response")).get("media").asInstanceOf[String]
    val seed = seedOf(slot.slot)
    def mock(seedopts: (String, Object)*): ProjectNameSDK = {
      val values = new ArrayList[Object]()
      seed.foreach(b => values.add(I(b & 0xff)))
      val content = merge(om("data" -> values, "type" -> media), om(seedopts*))
      val id = params(slot.point).values().toArray.headOption.map(String.valueOf).getOrElse("p1")
      ProjectNameSDK.testSDK(om(
        "entity" -> om(slot.entity -> om(id -> om("id" -> id))),
        "binary" -> om(slot.entity -> om(id -> om((if ("" == slot.slot) "$body" else slot.slot) -> content)))),
        om("feature" -> om("binary" -> om("active" -> B(true)))))
    }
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
    }
    out.toSeq
  }

  def main(args: Array[String]): Unit = {
    val (read, write, multipart) = slots()
    // An SDK need not declare a binary slot; the binary lanes require the
    // counted lines, so a skip there still fails them.
    if (read.isEmpty && write.isEmpty && multipart.isEmpty) {
      println("binary: skipped, this SDK declares no binary slot")
      return
    }
    writers = write

    val store = storeCases(read)
    val storeFailures = new ArrayList[String]()
    for ((name, run) <- store) {
      try { run(); println("ok " + name) }
      catch { case e: Throwable => storeFailures.add(name + ": " + unwrapped(e)) }
    }
    storeFailures.forEach(f => println("FAILED " + f))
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
    println("binary: ran " + ran + " case(s), " + failures.size() + " failed")
    if (all.isEmpty) println("FAILED this SDK has no binary slot to drive")
    if (all.isEmpty || store.isEmpty || 0 < failures.size() || 0 < storeFailures.size()) System.exit(1)
  }
}
