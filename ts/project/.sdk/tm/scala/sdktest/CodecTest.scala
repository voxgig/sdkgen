// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a local listener that decodes what arrives. The
// cases come from the client's own config, so no case names an entity.
// Run: scala-cli run . --main-class SdkCodecTestMain

import java.lang.reflect.{InvocationTargetException, Method}
import java.net.InetSocketAddress
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.function.BiFunction

import com.sun.net.httpserver.{HttpExchange, HttpServer}

import SCALAPACKAGE.core.{BinarySource, BinarySourceBase, BodyPlan, Config, Context, Helpers, Operation, ProjectNameSDK,
  SdkEntity, SdkError}

object SdkCodecTestMain {

  private val Latin1 = StandardCharsets.ISO_8859_1

  final case class Arrived(method: String, url: String, headers: Map[String, String], body: Array[Byte])

  final case class Expect(name: String, value: String, filename: String = null, mediaType: String = null,
      file: Boolean = false)

  final case class CodecCase(name: String, run: Listener => Unit)

  // A loopback origin that keeps each request and answers as the case says.
  final class Listener {
    private val server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0)
    private val arrivals = new ArrayList[Arrived]()

    @volatile var status: Int = 200
    @volatile var mediaType: String = "application/json"
    @volatile var body: Array[Byte] = Array.emptyByteArray

    val base: String = "http://127.0.0.1:" + server.getAddress.getPort

    server.createContext("/", (ex: HttpExchange) => {
      val headers = scala.collection.mutable.Map[String, String]()
      ex.getRequestHeaders.forEach((k, v) => headers.put(k.toLowerCase(java.util.Locale.ROOT), String.join(", ", v)))
      val sent = ex.getRequestBody.readAllBytes()
      arrivals.synchronized {
        arrivals.add(Arrived(ex.getRequestMethod, ex.getRequestURI.toString, headers.toMap, sent))
      }
      val reply = body
      ex.getResponseHeaders.set("Content-Type", mediaType)
      ex.sendResponseHeaders(status, if (reply.isEmpty) -1 else reply.length.toLong)
      if (reply.nonEmpty) ex.getResponseBody.write(reply)
      ex.close()
    })
    server.start()

    def stop(): Unit = server.stop(0)

    def answer(media: String, bytes: Array[Byte]): Unit = {
      mediaType = media
      body = bytes
    }

    def reset(): Unit = {
      arrivals.synchronized(arrivals.clear())
      status = 200
      mediaType = "application/json"
      body = Array.emptyByteArray
    }

    def arrivedCount(): Int = arrivals.synchronized(arrivals.size())

    def last(): Arrived = arrivals.synchronized {
      check(0 < arrivals.size(), "nothing arrived")
      arrivals.get(arrivals.size() - 1)
    }
  }

  private def check(cond: Boolean, msg: => String): Unit =
    if (!cond) throw new AssertionError(msg)

  private def same(label: String, exp: Object, act: Object): Unit =
    check(java.util.Objects.equals(exp, act), label + ": expected " + exp + ", got " + act)

  private def om(kv: (String, Object)*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    kv.foreach { case (k, v) => m.put(k, v) }
    m
  }

  private def merge(maps: JMap[String, Object]*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    maps.foreach(m.putAll)
    m
  }

  private def content(name: String): Array[Byte] = ("file:" + name + "\u0000ÿ\r\n--").getBytes(Latin1)

  private def text(bytes: Array[Byte]): String = new String(bytes, Latin1)

  private def unwrapped(err: Throwable): Throwable = err match {
    case e: InvocationTargetException if e.getCause != null => unwrapped(e.getCause)
    case e => e
  }

  private def mapOf(v: Object): JMap[String, Object] = Helpers.toMapAny(v)

  private def listOf(v: Object): Seq[Object] = v match {
    case l: JList[_] => l.toArray.toSeq
    case _ => Seq.empty
  }

  // The entity accessors of the client, by entity name.
  private def session(ent: Object): Boolean = ent.isInstanceOf[SCALAPACKAGE.core.BinarySessionEntity]

  private def accessors(client: ProjectNameSDK): Map[String, Method] =
    classOf[ProjectNameSDK].getMethods.toSeq
      .filter(m => classOf[SdkEntity].isAssignableFrom(m.getReturnType) && 1 == m.getParameterCount)
      .flatMap { m =>
        m.invoke(client, Seq[Object](null)*) match {
          case e: SdkEntity => Some(e.getName() -> m)
          case _ => None
        }
      }.toMap

  // Headers that state a transfer's length, range or condition. A value of a
  // test's own there would spoil it, so a point that requires one goes without.
  private val TRANSFER_HEADERS =
    Set("accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range")

  // The match and data a call on the point needs: its path parameters and the
  // fields its selector requires.
  def params(point: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    listOf(point.get("parts")).foreach {
      case s: String if s.startsWith("{") && s.endsWith("}") => out.put(s.substring(1, s.length - 1), "p1")
      case _ =>
    }
    mapOf(point.get("select")) match {
      case null =>
      case sel => listOf(sel.get("exist")).foreach(key => out.putIfAbsent(String.valueOf(key), "p1"))
    }
    val declared = mapOf(point.get("args"))
    for (arg <- listOf(if (declared == null) null else declared.get("header")).map(mapOf)) {
      val wire = if (arg.get("orig") == null) arg.get("name") else arg.get("orig")
      if (TRANSFER_HEADERS.contains(String.valueOf(wire).toLowerCase(java.util.Locale.ROOT))) {
        out.remove(String.valueOf(arg.get("name")))
      }
    }
    out
  }

  private def actionOf(point: JMap[String, Object]): String = mapOf(point.get("select")) match {
    case null => null
    case sel => sel.get("$action") match { case s: String => s; case _ => null }
  }

  private def rawBinary(part: JMap[String, Object]): Boolean =
    part != null && "raw" == part.get("kind") && java.lang.Boolean.TRUE == part.get("binary")

  private def pointsOf(ops: JMap[String, Object], opname: String): Seq[JMap[String, Object]] =
    if (ops == null || mapOf(ops.get(opname)) == null) Seq.empty
    else listOf(mapOf(ops.get(opname)).get("points")).map(mapOf).filter(_ != null)

  private val WRITES = Seq("create", "update", "patch")

  private def labelOf(ename: String, opname: String, point: JMap[String, Object]): String =
    ename + "." + opname + (if (actionOf(point) == null) "" else ":" + actionOf(point))

  private def isCoded(part: JMap[String, Object]): Boolean =
    part != null && Seq("form", "multipart", "raw").contains(part.get("kind"))

  // Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
  // sends the body of a write and reads the answer of a load.
  private def coded(): Seq[(String, Boolean)] = {
    val entities = mapOf(Config.sharedConfig().get("entity"))
    val enames = if (entities == null) Array.empty[String] else entities.keySet().toArray(Array.empty[String]).sorted
    enames.toSeq.flatMap { ename =>
      val ops = mapOf(mapOf(entities.get(ename)).get("op"))
      val opnames = if (ops == null) Array.empty[String] else ops.keySet().toArray(Array.empty[String]).sorted
      opnames.toSeq.flatMap { opname =>
        pointsOf(ops, opname).flatMap { point =>
          val sends = isCoded(mapOf(point.get("body")))
          val answers = isCoded(mapOf(point.get("response")))
          if (!sends && !answers) None
          else Some(labelOf(ename, opname, point) ->
            ((sends && WRITES.contains(opname)) || (answers && "load" == opname)))
        }
      }
    }
  }

  // The label of each endpoint left out, by the line that names it.
  private val left = scala.collection.mutable.LinkedHashMap[String, String]()

  // An operation's endpoints that a call reaches without a transfer header, for which the
  // suite has no value: another one is left out, by name. A call reaches its operation's
  // only endpoint, and the only one without an action, whatever it lacks.
  def reachable(ename: String, ops: JMap[String, Object], opname: String): Seq[JMap[String, Object]] = {
    val points = pointsOf(ops, opname)
    points.filter { point =>
      val rivals = points.count(one => actionOf(point) != null || actionOf(one) == null)
      val header = if (1 < rivals) transferHeader(point) else None
      if (header.nonEmpty && (isCoded(mapOf(point.get("body"))) || isCoded(mapOf(point.get("response"))))) {
        val label = labelOf(ename, opname, point)
        left("codec: " + label + " left out, its endpoint requires " + header.get) = label
      }
      header.isEmpty
    }
  }

  // The first transfer header the point's selector requires.
  private def transferHeader(point: JMap[String, Object]): Option[String] = {
    val chosen = mapOf(point.get("select"))
    val declared = mapOf(point.get("args"))
    val needed = listOf(if (chosen == null) null else chosen.get("exist"))
    listOf(if (declared == null) null else declared.get("header")).map(mapOf)
      .filter(arg => needed.contains(arg.get("name")))
      .map(arg => String.valueOf(if (arg.get("orig") == null) arg.get("name") else arg.get("orig")))
      .find(wire => TRANSFER_HEADERS.contains(wire.toLowerCase(java.util.Locale.ROOT)))
  }

  // An entity's slots as the generator defines them, each to the op that reads
  // it and the op that writes it: a raw binary load reads one, a raw binary
  // update, patch or create writes one, and an unnamed write is a slot only
  // beside an unnamed read.
  private def slots(ops: JMap[String, Object]): Map[String, (String, String)] = {
    val out = scala.collection.mutable.LinkedHashMap[String, (String, String)]()
    for (p <- pointsOf(ops, "load") if rawBinary(mapOf(p.get("response")))) {
      out(Option(actionOf(p)).getOrElse("")) = ("load", null)
    }
    for (o <- Seq("update", "patch", "create"); p <- pointsOf(ops, o) if rawBinary(mapOf(p.get("body")))) {
      val name = Option(actionOf(p)).getOrElse("")
      if ("" != name || out.contains("")) {
        val (r, w) = out.getOrElse(name, (null, null))
        if (w == null) out(name) = (r, o)
      }
    }
    out.toMap
  }

  private def writesSlot(ops: JMap[String, Object], opname: String, point: JMap[String, Object]): Boolean =
    rawBinary(mapOf(point.get("body"))) &&
      slots(ops).get(Option(actionOf(point)).getOrElse("")).exists(_._2 == opname)

  private def select(point: JMap[String, Object]): JMap[String, Object] =
    if (actionOf(point) == null) om() else om("$action" -> actionOf(point))

  private def op(ent: SdkEntity, opname: String, args: JMap[String, Object]): Object = opname match {
    case "load" => ent.load(args, null)
    case "create" => ent.create(args, null)
    case "update" => ent.update(args, null)
    case "patch" => ent.patch(args, null)
    case _ => throw new IllegalStateException("no operation " + opname)
  }

  // The entity's binary(slot), whose parameter the model decides.
  private def handle(ent: SdkEntity, slot: String): Object = {
    val binary = ent.getClass.getMethods.find(_.getName == "binary")
      .getOrElse(throw new IllegalStateException(ent.getName() + " has no binary()"))
    try binary.invoke(ent, (if (0 == binary.getParameterCount) Seq[Object]() else Seq[Object](if (slot == null) "" else slot))*)
    catch { case e: InvocationTargetException => throw unwrapped(e) }
  }

  private def call(target: Object, method: String, args: Object*): Object = {
    val m = target.getClass.getMethods.find(m => m.getName == method && m.getParameterCount == args.length)
      .getOrElse(throw new IllegalStateException("no method " + method))
    try m.invoke(target, args*)
    catch { case e: InvocationTargetException => throw unwrapped(e) }
  }

  // The data a form or multipart point is sent, and the parts it must arrive as.
  private def plan(body: JMap[String, Object]): (JMap[String, Object], Seq[Expect]) = {
    val data = new LinkedHashMap[String, Object]()
    val expect = scala.collection.mutable.ArrayBuffer[Expect]()
    val form = "form" == body.get("kind")
    listOf(body.get("fields")).map(mapOf).filter(_ != null).foreach { field =>
      val name = field.get("name").asInstanceOf[String]
      if (java.lang.Boolean.TRUE == field.get("binary")) {
        val mediaType = if (form) null else field.get("media") match {
          case s: String => s
          case _ => "application/octet-stream"
        }
        data.put(name, BinarySource.bytes(content(name), "/local/dir/" + name + ".bin", mediaType))
        expect += (if (form) Expect(name, text(content(name)))
          else Expect(name, text(content(name)),
            name.substring(name.lastIndexWhere(c => '/' == c || '\\' == c) + 1) + ".bin", mediaType, true))
      }
      else if ("deepObject" == field.get("style")) {
        val list = java.lang.Boolean.TRUE == field.get("list")
        data.put(name, if (list) java.util.List.of("a", "b c")
          else om("a" -> "b c", "d" -> java.util.List.of(om("e" -> java.util.List.of("f")))))
        expect += Expect(name + (if (list) "[]" else "[a]"), if (list) "a" else "b c")
        expect += Expect(name + (if (list) "[]" else "[d][0][e][]"), if (list) "b c" else "f")
      }
      else if (java.lang.Boolean.TRUE == field.get("list")) {
        data.put(name, java.util.List.of("a", "b c"))
        expect += Expect(name, "a")
        expect += Expect(name, "b c")
      }
      else field.get("join") match {
        case join: String =>
          data.put(name, java.util.List.of("a", "b"))
          expect += Expect(name, "a" + join + "b")
        case _ =>
          data.put(name, "v\"" + name + "\r\n")
          expect += Expect(name, text(("v\"" + name + "\r\n").getBytes(StandardCharsets.UTF_8)))
      }
    }
    (data, expect.toSeq)
  }

  private def multipart(arrived: Arrived): Seq[Expect] = {
    val ctype = arrived.headers.getOrElse("content-type", "")
    val boundary = "boundary=([^;]+)".r.findFirstMatchIn(ctype)
      .getOrElse(throw new AssertionError("no boundary in " + ctype)).group(1)
    val delim = "--" + boundary
    val body = text(arrived.body)
    check(body.endsWith(delim + "--\r\n"), "the body does not close")
    val chunks = body.split(java.util.regex.Pattern.quote(delim), -1)
    val Disp = "(?m)^Content-Disposition: form-data; name=\"([^\"]*)\"(?:; filename=\"([^\"]*)\")?\r?$".r
    val Ctype = "(?m)^Content-Type: (.*?)\r?$".r
    chunks.slice(1, chunks.length - 1).toSeq.map { chunk =>
      val at = chunk.indexOf("\r\n\r\n")
      val head = chunk.substring(2, at)
      val value = chunk.substring(at + 4, chunk.length - 2)
      val disp = Disp.findFirstMatchIn(head).getOrElse(throw new AssertionError("a part without a disposition: " + head))
      val ct = Ctype.findFirstMatchIn(head).map(_.group(1)).orNull
      if (disp.group(2) != null) Expect(disp.group(1), value, disp.group(2), ct, true)
      else Expect(disp.group(1), value)
    }
  }

  private def form(arrived: Arrived): Seq[Expect] = {
    val body = text(arrived.body)
    if (body.isEmpty) Seq.empty
    else body.split("&").toSeq.map { pair =>
      val eq = pair.indexOf('=')
      if (eq < 0) Expect(unescape(pair), "") else Expect(unescape(pair.substring(0, eq)), unescape(pair.substring(eq + 1)))
    }
  }

  // The bytes of a form-escaped text, as latin1.
  private def unescape(s: String): String = {
    val out = new java.io.ByteArrayOutputStream()
    var i = 0
    while (i < s.length) {
      s.charAt(i) match {
        case '+' => out.write(0x20)
        case '%' => out.write(Integer.parseInt(s.substring(i + 1, i + 3), 16)); i += 2
        case c => out.write(c.toInt)
      }
      i += 1
    }
    text(out.toByteArray)
  }

  private def client(net: Listener): ProjectNameSDK =
    new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> net.base, "auth" -> om("active" -> java.lang.Boolean.FALSE))))

  private def cases(): Seq[CodecCase] = {
    val out = scala.collection.mutable.ArrayBuffer[CodecCase]()
    val probe = new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> "http://127.0.0.1:1", "auth" -> om("active" -> java.lang.Boolean.FALSE))))
    val access = accessors(probe)
    val entities = mapOf(Config.sharedConfig().get("entity"))
    if (entities == null) return Seq.empty

    for (ename <- entities.keySet().toArray(Array.empty[String]).sorted if access.contains(ename)) {
      val accessor = access(ename)
      def entity(c: ProjectNameSDK): SdkEntity = accessor.invoke(c, Seq[Object](null)*).asInstanceOf[SdkEntity]
      val ops = mapOf(mapOf(entities.get(ename)).get("op"))
      val opnames = if (ops == null) Array.empty[String] else ops.keySet().toArray(Array.empty[String]).sorted

      for (opname <- opnames; point <- reachable(ename, ops, opname)) {
        val action = actionOf(point)
        val label = labelOf(ename, opname, point)
        val rb = mapOf(point.get("body"))
        val rs = mapOf(point.get("response"))
        val rbkind = if (rb == null) null else rb.get("kind")
        val writes = WRITES.contains(opname)

        if (("form" == rbkind || "multipart" == rbkind) && writes) {
          out += CodecCase(label + " sends a " + rbkind + " body", net => {
            val (data, expect) = plan(rb)
            net.answer("application/json", "{\"id\":\"p1\"}".getBytes(StandardCharsets.UTF_8))
            op(entity(client(net)), opname, merge(params(point), select(point), data))
            val arrived = net.last()
            val got = if ("form" == rbkind) form(arrived) else multipart(arrived)
            if ("form" == rbkind) same("content-type", rb.get("media"), arrived.headers.getOrElse("content-type", null))
            same("parts", expect, got.filter(g => expect.exists(_.name == g.name)))
          })
        }

        // An upload session's append is its driver's, not a slot.
        if ("raw" == rbkind && writes && !session(accessor.invoke(probe, Seq[Object](null)*))) {
          val binary = java.lang.Boolean.TRUE == rb.get("binary")
          val slot = writesSlot(ops, opname, point)
          out += CodecCase(label + " sends a raw " + (if (binary) "binary" else "text") + " body", net => {
            net.answer("application/json", "{\"id\":\"p1\"}".getBytes(StandardCharsets.UTF_8))
            val ent = entity(client(net))
            ent.data(params(point))
            ent.matchArgs(params(point))
            if (slot) {
              val got = call(handle(ent, action), "put",
                BinarySource.bytes(content(label), null, rb.get("media").asInstanceOf[String]), null, null)
              check(got eq ent, "put did not resolve to the entity")
              same("body", text(content(label)), text(net.last().body))
            }
            else if (binary) {
              val got = op(ent, opname, merge(params(point), select(point),
                om("$body" -> BinarySource.bytes(content(label), null, rb.get("media").asInstanceOf[String]))))
              check(got eq ent, opname + " did not resolve to the entity")
              same("body", text(content(label)), text(net.last().body))
            }
            else {
              op(ent, opname, merge(params(point), select(point), om("$body" -> ("text \"" + label + "\"\n"))))
              same("body", "text \"" + label + "\"\n", new String(net.last().body, StandardCharsets.UTF_8))
            }
            same("content-type", rb.get("media"), net.last().headers.getOrElse("content-type", null))
          })
        }

        // A bare stream past limit.buffer is refused before any request and read
        // no further, and one within it is sent; a session's append as well.
        if ("raw" == rbkind && writes) {
          out += CodecCase(label + " refuses a bare stream past limit.buffer, read no further", net => {
            net.answer("application/json", "{\"id\":\"p1\"}".getBytes(StandardCharsets.UTF_8))
            val small = new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> net.base, "auth" -> om("active" -> java.lang.Boolean.FALSE),
              "limit" -> om("buffer" -> java.lang.Integer.valueOf(1024)))))
            var pulled = 0
            def chunks(n: Int): java.io.InputStream = new java.io.InputStream {
              private var left = n
              override def read(): Int = throw new UnsupportedOperationException()
              override def read(b: Array[Byte], off: Int, len: Int): Int =
                if (left <= 0) -1
                else { pulled += 1; left -= 1; val k = Math.min(len, 512); java.util.Arrays.fill(b, off, off + k, 'b'.toByte); k }
            }
            val ent = entity(small)
            ent.data(params(point))
            ent.matchArgs(params(point))
            val refusal =
              try { op(ent, opname, merge(params(point), select(point), om("$body" -> chunks(64)))); null }
              catch { case e: SdkError => e }
            check(refusal != null, "a bare stream past limit.buffer was sent")
            same("code", "binary_too_large", refusal.code)
            check(refusal.msg.contains("client.binary.stream("), refusal.msg)
            check(pulled <= 4, "the stream was read on to chunk " + pulled)
            same("arrived", java.lang.Integer.valueOf(0), java.lang.Integer.valueOf(net.arrivedCount()))
            op(ent, opname, merge(params(point), select(point), om("$body" -> chunks(2))))
            same("sent", java.lang.Integer.valueOf(1024), java.lang.Integer.valueOf(net.last().body.length))
          })
        }

        // A raw binary body that is no slot is the operation's own: in test
        // mode it answers as declared, a record or text, and no bytes are kept.
        if (rawBinary(rb) && writes && !slots(ops).contains(Option(actionOf(point)).getOrElse("")) &&
            !session(accessor.invoke(probe, Seq[Object](null)*))) {
          out += CodecCase(ename + "." + opname + ": a plain raw binary body answers a record offline", _ => {
            val c = ProjectNameSDK.testSDK(om("entity" -> om(ename -> om("p1" -> params(point)))), null)
            val ent = entity(c)
            if ("create" != opname) {
              ent.data(params(point))
              ent.matchArgs(params(point))
            }
            val got = op(ent, opname, merge(params(point), select(point),
              om("$body" -> BinarySource.bytes(content("plain " + opname), null, rb.get("media").asInstanceOf[String]))))
            check(got eq ent, opname + " did not resolve to the entity")
            val record = mapOf(ent.data())
            check(record != null, "no record was answered")
            check((rs != null && "raw" == rs.get("kind")) || record.get("id") != null, "the record has no id: " + record)
            check(!String.valueOf(record).contains("plain "), "the bytes reached the record")
            val kept = c.features.toArray.toSeq.collectFirst { case t: SCALAPACKAGE.feature.TestFeature => t }
              .map(t => mapOf(t.slots()).get(ename)).orNull
            check(kept == null || mapOf(kept).isEmpty, "bytes were kept: " + kept)
          })
        }

        if (rs != null && "raw" == rs.get("kind") && "load" == opname) {
          val binary = java.lang.Boolean.TRUE == rs.get("binary")
          out += CodecCase(label + " reads a raw " + (if (binary) "binary" else "text") + " body", net => {
            val ent = entity(client(net))
            ent.data(params(point))
            ent.matchArgs(params(point))
            if (binary) {
              net.answer(rs.get("media").asInstanceOf[String], content(label))
              val bytes = call(handle(ent, action), "bytes", null, null)
              same("bytes", text(content(label)), text(bytes.asInstanceOf[Array[Byte]]))
              val refused =
                try { ent.load(merge(params(point), select(point)), null); null }
                catch { case e: SdkError => e }
              check(refused != null, "the plain load was not refused")
              same("code", "binary_sink_required", refused.code)
            }
            else {
              net.answer(rs.get("media").asInstanceOf[String], ("café " + label).getBytes(StandardCharsets.UTF_8))
              val explain = new LinkedHashMap[String, Object]()
              val ctrl = new LinkedHashMap[String, Object]()
              ctrl.put("explain", explain)
              val got = ent.load(merge(params(point), select(point)), ctrl)
              check(got eq ent, "load did not resolve to the entity")
              same("$body", "café " + label, mapOf(ent.data()).get("$body"))
              same("text", "café " + label, mapOf(explain.get("result")).get("text"))
            }
          })
        }
      }
    }
    out.toSeq
  }

  // The core read, the binary feature off: a file is a 200's body, as
  // stored, of a declared type and its declared length, whatever
  // system.fetch did.
  private def coreCases(): Seq[CodecCase] = {
    val probe = new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> "http://127.0.0.1:1", "auth" -> om("active" -> java.lang.Boolean.FALSE))))
    val access = accessors(probe)
    val entities = mapOf(Config.sharedConfig().get("entity"))
    if (entities == null) return Seq.empty
    val found = entities.keySet().toArray(Array.empty[String]).sorted
        .filter(e => access.contains(e) && !session(access(e).invoke(probe, Seq[Object](null)*))).flatMap { ename =>
      reachable(ename, mapOf(mapOf(entities.get(ename)).get("op")), "load")
        .filter(p => rawBinary(mapOf(p.get("response")))).map(p => (ename, p))
    }.headOption
    found match {
      case None => Seq.empty
      case Some((ename, point)) =>
        val media = String.valueOf(mapOf(point.get("response")).get("media"))
        var sent: JMap[String, Object] = null
        var cancels = 0
        var answer: () => JMap[String, Object] = () => null
        def reply(status: Int, headers: Seq[(String, String)], chunks: Seq[Array[Byte]], broken: String = null): Unit =
          answer = () => {
            val hs = new LinkedHashMap[String, Object]()
            hs.put("content-type", media)
            headers.foreach { case (k, v) => hs.put(k, v) }
            val q = scala.collection.mutable.Queue[Array[Byte]](chunks*)
            val in = new java.io.InputStream {
              private var cur: Array[Byte] = Array.emptyByteArray
              private var at = 0
              override def read(): Int = throw new java.io.IOException("one byte")
              override def read(b: Array[Byte], off: Int, len: Int): Int = {
                if (at >= cur.length) {
                  if (q.isEmpty) { if (broken != null) throw new java.io.IOException(broken); return -1 }
                  cur = q.dequeue(); at = 0
                }
                val n = Math.min(len, cur.length - at)
                System.arraycopy(cur, at, b, off, n); at += n; n
              }
              override def close(): Unit = cancels += 1
            }
            om("status" -> java.lang.Integer.valueOf(status), "statusText" -> "OK", "headers" -> hs, "stream" -> in)
          }
        val fetch: BiFunction[String, JMap[String, Object], Object] = (_, d) => { sent = mapOf(d.get("headers")); answer() }
        def read(): Array[Byte] = {
          cancels = 0
          val c = new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> "http://core.test", "auth" -> om("active" -> java.lang.Boolean.FALSE),
            "system" -> om("fetch" -> fetch))))
          val ent = access(ename).invoke(c, Seq[Object](null)*).asInstanceOf[SdkEntity]
          ent.data(params(point))
          ent.matchArgs(params(point))
          call(handle(ent, actionOf(point)), "bytes", null, null).asInstanceOf[Array[Byte]]
        }
        def refusal(): SdkError = try { read(); throw new AssertionError("expected a refusal") }
          catch { case e: SdkError => e; case e: java.lang.reflect.InvocationTargetException => unwrapped(e).asInstanceOf[SdkError] }
        def b(s: String) = s.getBytes(StandardCharsets.UTF_8)
        def add(name: String)(run: => Unit): CodecCase = CodecCase("H31 " + ename + ": " + name, _ => run)
        Seq(
          add("an answer listing only identity is the file, asked for as stored") {
            reply(200, Seq("content-encoding" -> "identity, IDENTITY"), Seq(b("stored")))
            same("bytes", "stored", new String(read(), StandardCharsets.UTF_8))
            same("asked as stored", "identity", sent.get("accept-encoding"))
          },
          add("a coded answer is refused") {
            reply(200, Seq("content-encoding" -> "gzip"), Seq(b("decoded")))
            val e = refusal()
            same("code", "binary_type_unexpected", e.code)
            check(e.getMessage.contains("content-encoding gzip"), e.getMessage)
            check(1 <= cancels, "not released")
          },
          add("an undeclared type is refused") {
            answer = () => om("status" -> java.lang.Integer.valueOf(200), "statusText" -> "OK",
              "headers" -> om("content-type" -> "text/html"), "body" -> "<html>")
            same("code", "binary_type_unexpected", refusal().code)
          },
          add("a body short of its declared length is truncated") {
            reply(200, Seq("content-length" -> "200"), Seq(new Array[Byte](100)))
            val e = refusal()
            same("code", "binary_truncated", e.code)
            check(e.getMessage.contains("100 of the 200 bytes"), e.getMessage)
          },
          add("a body longer than its declared length is truncated") {
            reply(200, Seq("content-length" -> "10"), Seq(new Array[Byte](100)))
            val e = refusal()
            check("binary_truncated" == e.code && e.getMessage.contains("more than the 10 bytes"), e.getMessage)
          },
          add("a read that fails is truncated, its text unseen") {
            reply(200, Seq("content-length" -> "100"), Seq(new Array[Byte](40)), "PLATFORM-TEXT reset")
            val e = refusal()
            same("code", "binary_truncated", e.code)
            check(e.getMessage.contains("The transfer stopped after 40 of 100 bytes."), e.getMessage)
            check(!(e.getMessage + e.result).contains("PLATFORM-TEXT"), e.getMessage)
          },
          add("a length that does not fit is too large; one not all digits is undeclared") {
            reply(200, Seq("content-length" -> "99999999999999999999"), Seq(b("x")))
            same("unfit", "binary_too_large", refusal().code)
            reply(200, Seq("content-length" -> "0x1"), Seq(b("xyz")))
            same("undeclared", "xyz", new String(read(), StandardCharsets.UTF_8))
          },
          add("only a 200 carries the file") {
            for (status <- Seq(204, 206, 304)) {
              reply(status, Nil, Seq(b("x")))
              val e = refusal()
              same("code " + status, "request_status", e.code)
              same("status", java.lang.Integer.valueOf(status), java.lang.Integer.valueOf(e.status))
            }
          })
    }
  }

  def main(args: Array[String]): Unit = {
    val all = cases() ++ coreCases() ++ CodecJoins.cases()
    val failures = new ArrayList[String]()
    var ran = 0

    val net = new Listener()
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
    finally {
      net.stop()
      CodecJoins.stop()
    }

    failures.forEach(f => println("FAILED " + f))
    left.keys.foreach(line => println(line))
    val points = coded()
    val missed = points.collect { case (label, true) => label }.filter(label =>
      !left.values.exists(_ == label) && !all.exists(_.name.startsWith(label + " ")))
    if (points.nonEmpty && !points.exists(_._2)) {
      println("codec: skipped, the suite sends what a write sends and reads what a load reads, " +
        "so it drives none of " + points.map(_._1).mkString(", "))
    }
    println(CodecJoins.originsLine())
    println("codec: ran " + ran + " case(s), " + failures.size() + " failed")
    if (points.isEmpty) println("FAILED no form, multipart or raw point was found")
    if (missed.nonEmpty) println("FAILED no case drives " + missed.mkString(", "))
    if (points.isEmpty || missed.nonEmpty || 0 < failures.size()) System.exit(1)
  }
}


// What the other features and the transport learn about files, through the
// client: the test feature's byte store, other origins and the connect and
// idle limits at the fetcher, retry, metrics, audit, validate, and the joins.
object CodecJoins {

  import SdkCodecTestMain.{CodecCase, Listener}
  import SCALAPACKAGE.feature.{AuditFeature, MetricsFeature, RetryFeature, TestFeature, TimeoutFeature,
    ValidateFeature}
  import SCALAPACKAGE.utility.{Binary, Transfer}

  private val CAPABILITY = "CAP-k3y-q8w2"
  private val CREDENTIAL = "CRED-z7x1v5"

  private var refusedCount = 0
  private var followedCount = 0
  private var leakedCount = 0

  def originsLine(): String =
    "binary: origins refused " + refusedCount + " redirect(s), followed " + followedCount +
      ", leaked " + leakedCount + " credential(s)"

  private def check(cond: Boolean, msg: => String): Unit = if (!cond) throw new AssertionError(msg)

  private def same(label: String, exp: Object, act: Object): Unit = {
    val ok = (exp, act) match {
      case (a: java.lang.Number, b: java.lang.Number) => a.doubleValue == b.doubleValue
      case _ => java.util.Objects.equals(exp, act)
    }
    check(ok, label + ": expected " + exp + ", got " + act)
  }

  private def om(kv: (String, Object)*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    kv.foreach { case (k, v) => m.put(k, v) }
    m
  }

  private def I(n: Int): Object = java.lang.Integer.valueOf(n)

  private def refused(what: => Any): SdkError =
    try { what; throw new AssertionError("expected a refusal") }
    catch {
      case e: AssertionError => throw e
      case e: SdkError => e
      case e: Throwable => throw new AssertionError("expected an SDK error, got " + e, e)
    }

  private def bytesOf(v: Object): Array[Byte] = v match {
    case b: Array[Byte] => b
    case s: String => s.getBytes(StandardCharsets.UTF_8)
    case in: java.io.InputStream => try in.readAllBytes() finally in.close()
    case _ => Array.emptyByteArray
  }

  private def text(v: Object): String = new String(bytesOf(v), StandardCharsets.ISO_8859_1)

  private def status(res: Object): Int = Helpers.toMapAny(res).get("status").asInstanceOf[java.lang.Number].intValue

  private def header(res: Object, name: String): String =
    SCALAPACKAGE.core.Response.headerValue(Helpers.toMapAny(res).get("headers"), name)

  // A context for one call through a client's utility.
  private def ctxOf(client: ProjectNameSDK, opname: String, extra: (String, Object)*): Context = {
    val u = client.getUtility()
    val ctx = u.makeContext(merge(om("opname" -> opname, "utility" -> u), om(extra*)), client.getRootCtx())
    ctx
  }

  private def merge(a: JMap[String, Object], b: JMap[String, Object]): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object](a)
    m.putAll(b)
    m
  }

  private def rawRead(): JMap[String, Object] = om("response" -> om("kind" -> "raw", "binary" -> java.lang.Boolean.TRUE))

  // The two origins: the API on 127.0.0.1, the other on localhost.
  final class Origin(host: String, route: (String, Int) => (Int, Seq[(String, String)], String)) {
    private val server = HttpServer.create(new InetSocketAddress(host, 0), 0)
    private val workers = java.util.concurrent.Executors.newCachedThreadPool()
    val arrivals = new ArrayList[(String, String, Map[String, String], Array[Byte])]()
    val base: String = "http://" + host + ":" + server.getAddress.getPort
    server.setExecutor(workers)
    server.createContext("/", (ex: HttpExchange) => {
      val headers = scala.collection.mutable.Map[String, String]()
      ex.getRequestHeaders.forEach((k, v) => headers.put(k.toLowerCase(java.util.Locale.ROOT), String.join(", ", v)))
      val body = ex.getRequestBody.readAllBytes()
      arrivals.synchronized(arrivals.add((ex.getRequestMethod, ex.getRequestURI.toString, headers.toMap, body)))
      val (code, hs, out) = route(ex.getRequestURI.getPath, 0)
      hs.foreach { case (k, v) => ex.getResponseHeaders.set(k, v) }
      val bytes = out.getBytes(StandardCharsets.UTF_8)
      ex.sendResponseHeaders(code, if (bytes.isEmpty) -1 else bytes.length.toLong)
      if (bytes.nonEmpty) ex.getResponseBody.write(bytes)
      ex.close()
    })
    server.start()
    def reset(): Unit = arrivals.synchronized(arrivals.clear())
    def stop(): Unit = { server.stop(0); workers.shutdownNow() }
    def paths: Seq[String] = arrivals.synchronized(arrivals.toArray.toSeq.map(_.asInstanceOf[(String, String, Map[String, String], Array[Byte])]._2))
    def all: Seq[(String, String, Map[String, String], Array[Byte])] =
      arrivals.synchronized(arrivals.toArray.toSeq.map(_.asInstanceOf[(String, String, Map[String, String], Array[Byte])]))
  }

  private lazy val other = new Origin("localhost", (_, _) => (200, Seq("Content-Type" -> "text/plain"), "BYTES"))
  private lazy val api = new Origin("127.0.0.1", (path, _) => path match {
    case "/dl-out" => (302, Seq("Location" -> (other.base + "/file?sig=" + CAPABILITY + "&x=1")), "")
    case "/dl-in" => (302, Seq("Location" -> "/file"), "")
    case "/up-out" => (307, Seq("Location" -> (other.base + "/up")), "")
    case "/up-in" => (307, Seq("Location" -> "/up-landed"), "")
    case "/far" => (302, Seq("Location" -> (other.base + "/far?sig=" + CAPABILITY)), "")
    case "/dl-odd" => (302, Seq("Location" -> ("https://my_bucket.example.test/file?sig=" + CAPABILITY)), "")
    case "/miscoded" => (503, Seq("Content-Type" -> "text/plain", "Content-Encoding" -> "gzip"), "no gzip at all")
    case _ => (200, Seq("Content-Type" -> "text/plain"), "BYTES")
  })

  // The limits listener: a stall never answers until the suite ends.
  private val released = new java.util.concurrent.CountDownLatch(1)
  private lazy val limits: HttpServer = {
    val server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0)
    server.setExecutor(java.util.concurrent.Executors.newCachedThreadPool(r => {
      val t = new Thread(r); t.setDaemon(true); t
    }))
    server.createContext("/", (ex: HttpExchange) => {
      try {
        ex.getRequestURI.getPath match {
          case "/silent" => released.await(20, java.util.concurrent.TimeUnit.SECONDS)
          case "/stall-headers" =>
            ex.sendResponseHeaders(200, 0); ex.getResponseBody.flush()
            released.await(20, java.util.concurrent.TimeUnit.SECONDS)
          case "/stall-body" =>
            ex.sendResponseHeaders(200, 0); ex.getResponseBody.write("abc".getBytes); ex.getResponseBody.flush()
            released.await(20, java.util.concurrent.TimeUnit.SECONDS)
          case "/stall-upload" => released.await(20, java.util.concurrent.TimeUnit.SECONDS)
          case "/trickle" =>
            ex.getRequestBody.readAllBytes()
            ex.sendResponseHeaders(200, 0)
            for (_ <- 1 to 8) { ex.getResponseBody.write('x'); ex.getResponseBody.flush(); Thread.sleep(80) }
          case _ => ex.sendResponseHeaders(200, -1)
        }
      }
      catch { case _: Exception => }
      finally ex.close()
    })
    server.start()
    server
  }
  private def limitsBase = "http://127.0.0.1:" + limits.getAddress.getPort

  def stop(): Unit = {
    released.countDown()
    for (s <- Seq(() => api.stop(), () => other.stop(), () => limits.stop(0))) try s() catch { case _: Exception => }
  }

  private def credentialHeaders(): JMap[String, Object] =
    om("authorization" -> ("Bearer " + CREDENTIAL), "cookie" -> ("s=" + CREDENTIAL))

  private def leaked(): Int = other.all.count { case (_, _, hs, _) =>
    hs.values.exists(_.contains(CREDENTIAL)) || hs.contains("authorization") || hs.contains("cookie")
  }

  private def live(binary: (String, Object)*): ProjectNameSDK = liveWith(om("binary" -> om(binary*)))

  private def liveWith(feature: JMap[String, Object]): ProjectNameSDK =
    new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> api.base, "auth" -> om("active" -> java.lang.Boolean.FALSE), "feature" -> feature)))

  private def fetch(client: ProjectNameSDK, url: String, fetchdef: JMap[String, Object], point: JMap[String, Object] = null): (Context, Object) = {
    val ctx = ctxOf(client, "load")
    if (point != null) ctx.point = point
    (ctx, ctx.utility.fetcher(ctx, url, fetchdef))
  }

  private def stream(bytes: Array[Byte]): java.io.InputStream = new java.io.ByteArrayInputStream(bytes)

  private def originCases(): Seq[CodecCase] = {
    def add(name: String)(run: => Unit): CodecCase = CodecCase("origins " + name, _ => {
      api.reset(); other.reset()
      try run
      finally leakedCount += leaked()
    })

    Seq(
      add("O1 a download follows to another loopback origin, the capability masked") {
        val client = live()
        val (ctx, res) = fetch(client, api.base + "/dl-out", om("method" -> "GET", "headers" -> credentialHeaders(),
          "transfer" -> om("direction" -> "read", "slot" -> "s")))
        same("status", I(200), I(status(res)))
        same("body", "BYTES", text(Helpers.toMapAny(res).get("body")))
        same("arrivals", Seq("/dl-out"), api.paths)
        same("other", Seq("/file?sig=" + CAPABILITY + "&x=1"), other.paths)
        check(0 == leaked(), "the other origin got a credential")
        val quoted = String.valueOf(ctx.utility.clean(ctx, "redirected to " + other.base + "/file?sig=" + CAPABILITY + "&x=1"))
        check(!quoted.contains(CAPABILITY), quoted)
        followedCount += 1
      },
      add("O2 without a transfer the rule is as before") {
        val client = live()
        val (ctx, res) = fetch(client, api.base + "/dl-out", om("method" -> "GET", "headers" -> credentialHeaders()))
        same("status", I(200), I(status(res)))
        val quoted = String.valueOf(ctx.utility.clean(ctx, "sig=" + CAPABILITY))
        check(quoted.contains(CAPABILITY), "a capability was registered without a transfer: " + quoted)
        val (_, put) = fetch(client, api.base + "/up-out", om("method" -> "PUT", "body" -> "abc".getBytes))
        same("put", I(307), I(status(put)))
        followedCount += 1
      },
      // With retry on, where this SDK carries it: it repeats no refusal.
      add("O3 an upload never follows to another origin") {
        val carried = Helpers.toMapAny(Config.sharedConfig().get("feature"))
        val client = liveWith(if (carried == null || carried.get("retry") == null) om()
          else om("retry" -> om("active" -> java.lang.Boolean.TRUE, "delay" -> om("min" -> I(1)))))
        for (fetchdef <- Seq(
            om("method" -> "PUT", "body" -> "abc".getBytes, "transfer" -> om("direction" -> "write")),
            om("method" -> "PUT", "body" -> stream("abc".getBytes), "transfer" -> om("direction" -> "write")),
            om("method" -> "PUT", "body" -> "abc".getBytes, "transfer" -> om("direction" -> "read")))) {
          val err = refused(fetch(client, api.base + "/up-out", merge(fetchdef, om("headers" -> credentialHeaders()))))
          same("code", "binary_redirect_refused", err.code)
          check(err.msg.contains("an upload never follows a redirect to another origin"), err.msg)
          refusedCount += 1
        }
        same("arrivals", Seq("/up-out", "/up-out", "/up-out"), api.paths)
        same("other", Nil, other.paths)
      },
      add("O4 an allow-listed host takes the upload, without the credential") {
        val client = live("hosts" -> java.util.List.of("localhost"))
        val (_, res) = fetch(client, api.base + "/up-out", om("method" -> "PUT", "body" -> "abc".getBytes,
          "headers" -> credentialHeaders(), "transfer" -> om("direction" -> "write")))
        same("status", I(200), I(status(res)))
        same("body", "abc", new String(other.all.head._4))
        check(0 == leaked(), "the other origin got a credential")
        followedCount += 1
      },
      add("O5 a stream without reopen is not sent again") {
        val err = refused(fetch(live(), api.base + "/up-in", om("method" -> "PUT", "body" -> stream("abc".getBytes),
          "transfer" -> om("direction" -> "write"))))
        same("code", "binary_redirect_refused", err.code)
        check(err.msg.contains("cannot be sent again"), err.msg)
        same("arrivals", I(1), I(api.paths.size))
        refusedCount += 1
      },
      add("O6 a stream with reopen is sent again on the same origin") {
        var reopened = 0
        val reopen: java.util.function.Supplier[java.io.InputStream] = () => { reopened += 1; stream("abc".getBytes) }
        val (_, res) = fetch(live(), api.base + "/up-in", om("method" -> "PUT", "body" -> stream("abc".getBytes),
          "reopen" -> reopen, "headers" -> credentialHeaders(), "transfer" -> om("direction" -> "write")))
        same("status", I(200), I(status(res)))
        same("reopened", I(1), I(reopened))
        same("bodies", Seq("abc", "abc"), api.all.map(a => new String(a._4)))
        check(api.all.last._3.contains("authorization"), "the same origin lost its credential")
        followedCount += 1
      },
      add("O7 a download to a host the list does not name is refused") {
        val err = refused(fetch(live("hosts" -> java.util.List.of("cdn.example.com")), api.base + "/dl-out",
          om("method" -> "GET", "transfer" -> om("direction" -> "read"))))
        same("code", "binary_redirect_refused", err.code)
        check(!err.msg.contains(CAPABILITY), err.msg)
        same("other", Nil, other.paths)
        refusedCount += 1
      },
      add("O8 the hop rule") {
        val client = live()
        val ctx = ctxOf(client, "load")
        def hop(from: String, to: String, write: Boolean = false, hosts: Seq[String] = Nil): String = {
          val c = if (hosts.isEmpty) ctx else ctxOf(new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> api.base, "auth" -> om("active" -> java.lang.Boolean.FALSE),
            "feature" -> om("binary" -> om("hosts" -> java.util.List.of(hosts*)))))), "load")
          Transfer.hopRefusal(c, om("direction" -> (if (write) "write" else "read")), om(),
            java.net.URI.create(from), java.net.URI.create(to))
        }
        check(null == hop("https://a.test/x", "https://b.test/y"), "https to another https origin")
        check(null != hop("https://a.test/x", "http://b.test/y"), "https to http elsewhere")
        check(null != hop("https://a.test/x", "http://a.test/y"), "https to http on the same host")
        check(null != hop("https://127.0.0.1/x", "http://localhost/y"), "https loopback to http")
        check(null != hop("http://a.test/x", "http://b.test/y"), "http to another non-loopback origin")
        check(null != hop("http://a.test/x", "ftp://a.test/y"), "ftp")
        check(null == hop("http://127.0.0.1:1/x", "http://localhost:2/y"), "loopback over http")
        check(null == hop("http://a.test/x", "http://b.test/y", hosts = Seq("b.test")), "a listed http host")
        check(null != hop("https://a.test/x", "http://b.test/y", hosts = Seq("b.test")), "listed, but https to http")
        check(null != hop("https://a.test/x", "https://b.test/y", write = true), "an upload elsewhere")
      },
      // java.net.URI reads no host of such a name, and its client takes no such URI.
      add("O9 a host that the client does not reach is refused without its URL") {
        for (hosts <- Seq(Nil, Seq("my_bucket.example.test"), Seq("null"))) {
          val client = if (hosts.isEmpty) live() else live("hosts" -> java.util.List.of(hosts*))
          val ctx = ctxOf(client, "load")
          val err = refused(ctx.utility.fetcher(ctx, api.base + "/dl-odd",
            om("method" -> "GET", "transfer" -> om("direction" -> "read"))))
          same("code", "binary_redirect_refused", err.code)
          check(err.msg.contains("its host is one that Java's HTTP client does not reach"), err.msg)
          val masked = String.valueOf(ctx.utility.clean(ctx, "at sig=" + CAPABILITY))
          check(!masked.contains(CAPABILITY), "its URL is no secret of the call")
          refusedCount += 1
        }
        same("arrivals", Seq("/dl-odd", "/dl-odd", "/dl-odd"), api.paths)
      },
      add("O10 an error answer that is not coded as it says is the SDK's own failure") {
        val err = try { fetch(live(), api.base + "/miscoded", om("method" -> "GET"), om("response" -> om("kind" -> "raw"))); null }
          catch { case e: Throwable => e }
        check(err.isInstanceOf[RuntimeException] && err.getMessage.startsWith("fetch: response body is not valid gzip data"),
          String.valueOf(err))
      },
    )
  }

  private def timeoutOf(err: SdkError): String =
    if (err.timeout == null) "none" else String.valueOf(err.timeout.get("kind")) + " " + err.timeout.get("ms")

  private def limitCases(): Seq[CodecCase] = {
    // With retry and cache off: another attempt would find an upload's stream
    // spent, and a cache reads a body that declares no type.
    def client(opts: (String, Object)*): ProjectNameSDK =
      new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> limitsBase, "auth" -> om("active" -> java.lang.Boolean.FALSE),
        "feature" -> om("binary" -> om(opts*), "retry" -> om("active" -> java.lang.Boolean.FALSE),
          "cache" -> om("active" -> java.lang.Boolean.FALSE)))))
    def get(c: ProjectNameSDK, path: String, transfer: Boolean = true): Object = {
      val fetchdef = om("method" -> "GET")
      if (transfer) fetchdef.put("transfer", om("direction" -> "read"))
      fetch(c, limitsBase + path, fetchdef, rawRead())._2
    }
    def add(name: String)(run: => Unit): CodecCase = CodecCase("limits " + name, _ => run)
    Seq(
      add("L1 nothing answers within connect") {
        val err = refused(get(client("connect" -> I(60)), "/silent"))
        same("timeout", "connect 60", timeoutOf(err))
      },
      // The idle limit is several times the listener's turnaround on a loaded
      // machine, and far below the stall, which lasts until the suite ends.
      add("L2 headers, then no byte within idle") {
        val res = get(client("idle" -> I(1000)), "/stall-headers")
        same("status", I(200), I(status(res)))
        same("timeout", "idle 1000", timeoutOf(refused(text(Helpers.toMapAny(res).get("body")))))
      },
      add("L3 a body that stops within idle") {
        val res = get(client("idle" -> I(1000)), "/stall-body")
        same("timeout", "idle 1000", timeoutOf(refused(text(Helpers.toMapAny(res).get("body")))))
      },
      add("L4 an upload the server never reads") {
        val endless = new java.io.InputStream {
          override def read(): Int = 'z'
          override def read(b: Array[Byte], off: Int, len: Int): Int = { java.util.Arrays.fill(b, off, off + len, 'z'.toByte); len }
        }
        val err = refused(fetch(client("idle" -> I(100)), limitsBase + "/stall-upload",
          om("method" -> "PUT", "body" -> endless, "transfer" -> om("direction" -> "write")))._2)
        same("timeout", "idle 100", timeoutOf(err))
      },
      // An idle limit many times the trickle's gap, for a loaded machine.
      add("L5 a trickle within idle arrives") {
        same("body", "xxxxxxxx", text(Helpers.toMapAny(get(client("idle" -> I(1500)), "/trickle")).get("body")))
      },
      add("L6 a record request is not timed") {
        same("body", "xxxxxxxx", text(Helpers.toMapAny(get(client("connect" -> I(1), "idle" -> I(1)), "/trickle", false)).get("body")))
      },
      add("L7 the timeout feature applies the limits to a transfer and its deadline to a record") {
        def timed(c: ProjectNameSDK): Context = {
          val ctx = ctxOf(c, "load")
          ctx.point = rawRead()
          val f = new TimeoutFeature()
          f.init(ctx, om("active" -> java.lang.Boolean.TRUE, "ms" -> I(50)))
          ctx
        }
        // The idle limit outlasts the trickle's gap many times over.
        val c = client("idle" -> I(1500))
        val ctx = timed(c)
        val res = ctx.utility.fetcher(ctx, limitsBase + "/trickle", om("method" -> "GET", "transfer" -> om("direction" -> "read")))
        same("trickle", "xxxxxxxx", text(Helpers.toMapAny(res).get("body")))
        val ctx2 = timed(c)
        val stalled = ctx2.utility.fetcher(ctx2, limitsBase + "/stall-body", om("method" -> "GET", "transfer" -> om("direction" -> "read")))
        same("stall", "idle 1500", timeoutOf(refused(text(Helpers.toMapAny(stalled).get("body")))))
        val ctx3 = timed(c)
        val err = refused(ctx3.utility.fetcher(ctx3, limitsBase + "/silent", om("method" -> "GET")))
        same("code", "timeout", err.code)
        same("kind", "none", timeoutOf(err))
      },
      add("L8 a byte that goes after the answer begins no limit") {
        var sent: java.io.InputStream = null
        val res = Transfer.timed(ctxOf(client("idle" -> I(100)), "load"), om("method" -> "PUT",
          "body" -> stream(new Array[Byte](9)), "transfer" -> om("direction" -> "write")), (_, fetchdef) => {
            sent = fetchdef.get("body").asInstanceOf[java.io.InputStream]
            om("status" -> I(200), "body" -> stream(new Array[Byte](4)))
          })
        same("sent", I(0), I(sent.read()))
        Thread.sleep(400)
        same("read", I(4), I(bytesOf(Helpers.toMapAny(res).get("body")).length))
      },
      add("L9 a body whose request has ended opens its source no more") {
        var opened = 0
        val source = new BinarySourceBase(null, null) {
          def kind: String = "bytes"
          def size: Long = 4L
          def replayable: Boolean = true
          def open(ctx: Context): java.io.InputStream = { opened += 1; stream(new Array[Byte](4)) }
        }
        val plan = new BodyPlan(Seq(source), null)
        val body = plan.open(ctxOf(client(), "load"), null)
        plan.release()
        val read = try String.valueOf(body.read(new Array[Byte](4), 0, 4)) catch { case e: java.io.IOException => e.getMessage }
        same("read", "closed", read)
        same("opened", I(0), I(opened))
      },
      add("L10 an interrupt of the caller's thread ends the call, and stays set") {
        val said = new java.util.concurrent.CompletableFuture[String]()
        val caller = new Thread(() => {
          said.complete(try { get(client("connect" -> I(20000)), "/silent"); "answered" }
            catch { case e: Throwable => e.getMessage + " " + Thread.currentThread().isInterrupted })
          ()
        })
        caller.start()
        Thread.sleep(200)
        caller.interrupt()
        same("said", "interrupted true", said.get(10, java.util.concurrent.TimeUnit.SECONDS))
      },
      add("L11 a limit longer than nanoseconds count is none that has passed") {
        val most = java.lang.Long.valueOf(9007199254740991L)
        same("body", "xxxxxxxx", text(Helpers.toMapAny(get(client("connect" -> most, "idle" -> most), "/trickle")).get("body")))
      },
      add("L12 an error of the virtual machine comes as it is") {
        val own = new StackOverflowError("own")
        val err = try { Transfer.timed(ctxOf(client(), "load"), om("method" -> "GET"), (_, _) => throw own); null }
          catch { case e: Throwable => e }
        check(err eq own, String.valueOf(err))
      },
    )
  }

  // Retry over a scripted transport.
  private def retryCases(): Seq[CodecCase] = {
    final class Script(statuses: Int*) {
      val bodies = new ArrayList[Object]()
      val sent = new ArrayList[String]()
      private var at = 0
      val fetcher: SCALAPACKAGE.core.FetcherFn = (_, _, fetchdef) => {
        bodies.add(fetchdef.get("body"))
        fetchdef.get("body") match {
          case in: java.io.InputStream => sent.add(new String(in.readAllBytes()))
          case b: Array[Byte] => sent.add(new String(b))
          case _ =>
        }
        val code = statuses(Math.min(at, statuses.length - 1)); at += 1
        om("status" -> I(code), "statusText" -> "", "headers" -> om(), "body" -> "", "json" -> ((() => null): java.util.function.Supplier[Object]))
      }
    }
    def retried(script: Script): Context = {
      val ctx = ctxOf(live(), "update")
      ctx.utility.fetcher = script.fetcher
      new RetryFeature().init(ctx, om("active" -> java.lang.Boolean.TRUE, "minDelay" -> I(1), "maxDelay" -> I(2),
        "retries" -> I(2), "jitter" -> java.lang.Boolean.FALSE))
      ctx
    }
    def add(name: String)(run: => Unit): CodecCase = CodecCase("retry " + name, _ => run)
    Seq(
      add("D1 a stream with reopen is sent again, fresh each time") {
        val script = new Script(503, 503, 200)
        var reopened = 0
        val reopen: java.util.function.Supplier[java.io.InputStream] = () => { reopened += 1; stream("abc".getBytes) }
        val ctx = retried(script)
        val res = ctx.utility.fetcher(ctx, "u", om("method" -> "PUT", "body" -> stream("abc".getBytes), "reopen" -> reopen))
        same("status", I(200), I(status(res)))
        same("reopened", I(2), I(reopened))
        same("sent", java.util.List.of("abc", "abc", "abc"), script.sent)
        check(3 == script.bodies.stream().distinct().count(), "a body was sent twice")
      },
      add("D2 a stream without reopen is spent, not retried") {
        val script = new Script(503)
        val ctx = retried(script)
        val err = refused(ctx.utility.fetcher(ctx, "u", om("method" -> "PUT", "body" -> stream("abc".getBytes))))
        same("code", "binary_source_spent", err.code)
        check(err.msg.contains("status 503") && err.msg.contains("cannot be sent again"), err.msg)
        same("cause", "status 503", err.getCause.getMessage)
        same("calls", I(1), I(script.bodies.size()))
      },
      add("D3 a POST stream is not repeated") {
        val script = new Script(503)
        val reopen: java.util.function.Supplier[java.io.InputStream] = () => stream("abc".getBytes)
        val ctx = retried(script)
        same("status", I(503), I(status(ctx.utility.fetcher(ctx, "u",
          om("method" -> "POST", "body" -> stream("abc".getBytes), "reopen" -> reopen)))))
        same("calls", I(1), I(script.bodies.size()))
      },
      add("D4 a POST stream with an idempotency key is repeated") {
        val script = new Script(503, 200)
        val reopen: java.util.function.Supplier[java.io.InputStream] = () => stream("abc".getBytes)
        val ctx = retried(script)
        same("status", I(200), I(status(ctx.utility.fetcher(ctx, "u", om("method" -> "POST",
          "headers" -> om("Idempotency-Key" -> "k1"), "body" -> stream("abc".getBytes), "reopen" -> reopen)))))
        same("calls", I(2), I(script.bodies.size()))
      },
      add("D5 bytes are retried as before") {
        val script = new Script(503, 503, 200)
        val ctx = retried(script)
        same("status", I(200), I(status(ctx.utility.fetcher(ctx, "u", om("method" -> "POST", "body" -> "abc".getBytes)))))
        same("calls", I(3), I(script.bodies.size()))
      },
      add("D6 a download that fails inside its body is not requested again") {
        var calls = 0
        val ctx = ctxOf(live(), "load")
        ctx.utility.fetcher = (_, _, _) => {
          calls += 1
          val broken = new java.io.InputStream {
            private var n = 0
            override def read(): Int = { n += 1; if (n > 2) throw new java.io.IOException("half") else 'h' }
          }
          om("status" -> I(200), "headers" -> om(), "body" -> broken)
        }
        new RetryFeature().init(ctx, om("active" -> java.lang.Boolean.TRUE, "minDelay" -> I(1)))
        val res = ctx.utility.fetcher(ctx, "u", om("method" -> "GET", "transfer" -> om("direction" -> "read")))
        same("status", I(200), I(status(res)))
        same("calls", I(1), I(calls))
        val failed = try { bytesOf(Helpers.toMapAny(res).get("body")); false } catch { case _: java.io.IOException => true }
        check(failed, "the body read did not fail")
      },
    )
  }

  // Metrics and audit over contexts that carry a transfer.
  private def countCases(): Seq[CodecCase] = Seq(CodecCase("metrics and audit E1 count bytes, never hold them", _ => {
    val client = live()
    val metrics = new MetricsFeature()
    val audit = new AuditFeature()
    val root = client.getRootCtx()
    metrics.init(root, om("active" -> java.lang.Boolean.TRUE))
    audit.init(root, om("active" -> java.lang.Boolean.TRUE))
    def run(opname: String, action: String, transfer: JMap[String, Object], body: Array[Byte]): Unit = {
      val ctrl = if (transfer == null) om() else om("transfer" -> transfer)
      val req = if (action == null) om() else om("$action" -> action)
      val ctx = ctxOf(client, opname, "ctrl" -> ctrl,
        (if ("update" == opname) "reqdata" else "reqmatch") -> req)
      if (body != null) {
        ctx.spec = new SCALAPACKAGE.core.Spec(om())
        ctx.spec.body = body
      }
      metrics.prePoint(ctx)
      metrics.preDone(ctx)
      audit.preDone(ctx)
    }
    run("load", "audio", om("slot" -> "audio", "direction" -> "read", "count" -> I(5)), null)
    run("load", "audio", om("slot" -> "audio", "direction" -> "read", "bytes" -> Array[Byte](1, 2, 3)), null)
    run("update", "audio", om("slot" -> "audio", "direction" -> "write"), Array[Byte](1, 2, 3, 4))
    run("list", null, null, null)
    same("total", "{read=8, written=4}", String.valueOf(metrics.total.bytes))
    val ops = metrics.ops.keySet().toArray.toSeq.map(String.valueOf)
    val load = metrics.ops.values().toArray.toSeq.map(_.asInstanceOf[SCALAPACKAGE.feature.MetricsBucket])
      .zip(ops).find(_._2.endsWith("load:audio")).map(_._1).orNull
    check(load != null, "no load:audio bucket in " + ops)
    same("load", "{read=8, written=0}", String.valueOf(load.bytes))
    val list = metrics.ops.values().toArray.toSeq.map(_.asInstanceOf[SCALAPACKAGE.feature.MetricsBucket])
      .zip(ops).find(_._2.endsWith(".list")).map(_._1).orNull
    check(list != null && list.bytes == null, "the list bucket gained bytes")
    val records = audit.records.toArray.toSeq.map(r => Helpers.toMapAny(r))
    same("audit", "List(audio 5, audio 3, audio 4, none)", records.map(r =>
      if (r.containsKey("slot")) String.valueOf(r.get("slot")) + " " + r.get("bytes") else "none").toList.toString)
  }))

  // Validate's check of what the lift moved out of the data.
  private def validateCases(): Seq[CodecCase] = {
    val spec = om("`$OPEN`" -> java.lang.Boolean.TRUE, "title" -> "`$STRING`", "audio" -> "`$STRING`")
    def lifted(value: Object): (Object, Seq[String], JMap[String, Object]) = {
      val ctx = ctxOf(live(), "create")
      ctx.sources = om("audio" -> value)
      val payload = om("title" -> "t")
      val (checked, errs) = ValidateFeature.liftedContent(ctx, spec, payload)
      (checked, errs, payload)
    }
    def add(name: String)(run: => Unit): CodecCase = CodecCase("validate " + name, _ => run)
    Seq(
      add("F1 a source is file content, described") {
        val (checked, errs, payload) = lifted(BinarySource.bytes("secret-content"))
        same("errs", Nil, errs)
        same("spec", "`$ANY`", Helpers.toMapAny(checked).get("audio"))
        check(!String.valueOf(payload).contains("secret-content"), String.valueOf(payload))
      },
      add("F2 a list of sources, bytes and text") {
        same("errs", Nil, lifted(java.util.List.of(BinarySource.bytes("a"), "b".getBytes, "c"))._2)
      },
      add("F3 a number is not file content") {
        val errs = lifted(I(7))._2
        check(1 == errs.size && errs.head.contains("audio to be file content"), String.valueOf(errs))
      },
      add("F5 the callback hears of a wrong file, once and masked") {
        for (mode <- Seq("throw", "report"); (title, count) <- Seq[(Object, Int)]("t" -> 1, I(5) -> 2)) {
          val told = new ArrayList[JMap[String, Object]]()
          val ctx = ctxOf(live(), "create", "reqdata" -> om("title" -> title, "password" -> "hunter22"))
          ctx.op = new Operation(om("entity" -> "episode", "name" -> "create", "input" -> "data"))
          ctx.sources = om("audio" -> I(7))
          val f = new ValidateFeature()
          f.init(ctx, om("active" -> java.lang.Boolean.TRUE, "mode" -> mode))
          f.onInvalid = r => { told.add(r); () }
          val field = classOf[ValidateFeature].getDeclaredField("spec")
          field.setAccessible(true)
          field.set(f, om("episode" -> om("op" -> om("create" -> spec))))
          f.preSpec(ctx)
          check(("report" == mode) == (ctx.out.get("spec") == null), mode + ": " + ctx.out.get("spec"))
          check(1 == told.size, mode + ": told " + told.size)
          val errs = told.get(0).get("errs").asInstanceOf[JList[Object]]
          check(count == errs.size, mode + ": " + errs)
          check(String.valueOf(errs.get(0)).contains("audio to be file content"), String.valueOf(errs))
          same("password", "[redacted]", Helpers.toMapAny(told.get(0).get("data")).get("password"))
        }
      },
      add("F6 a source in a field that is not binary never reaches validate") {
        val ctx = ctxOf(live(), "create", "reqdata" -> om("title" -> BinarySource.bytes("x")))
        ctx.point = om("body" -> om("kind" -> "multipart", "fields" -> java.util.List.of(
          om("name" -> "audio", "binary" -> java.lang.Boolean.TRUE), om("name" -> "title"))))
        same("code", "binary_source_refused", refused(Binary.liftSources(ctx)).code)
      },
    )
  }

  // The test feature's byte store, at the mock transport.
  private def storeCases(): Seq[CodecCase] = {
    val entities = Helpers.toMapAny(Config.sharedConfig().get("entity"))
    val reads = for {
      ename <- entities.keySet().toArray(Array.empty[String]).sorted.toSeq
      ops = Helpers.toMapAny(Helpers.toMapAny(entities.get(ename)).get("op"))
      if ops != null && ops.get("load") != null
      p <- Helpers.toMapAny(ops.get("load")).get("points").asInstanceOf[JList[Object]].toArray.toSeq.map(Helpers.toMapAny)
      if TestFeature.slotKind(Config.sharedConfig(), ename, p, "load") == "read" && TestFeature.pathParams(p).nonEmpty
    } yield (ename, p)
    if (reads.isEmpty) return Nil
    val (ename, point) = reads.head
    val slot = Helpers.toMapAny(point.get("select")) match {
      case null => ""
      case sel => String.valueOf(sel.getOrDefault("$action", ""))
    }
    val writePoint = Helpers.toMapAny(Helpers.toMapAny(entities.get(ename)).get("op")) match {
      case null => null
      case ops => Seq("update", "patch", "create").flatMap(o => Option(Helpers.toMapAny(ops.get(o)))
        .map(_.get("points").asInstanceOf[JList[Object]].toArray.toSeq.map(Helpers.toMapAny)).getOrElse(Nil)
        .filter(p => TestFeature.slotKind(Config.sharedConfig(), ename, p, o) == "write" && slot == (Helpers.toMapAny(p.get("select")) match {
          case null => ""; case sel => String.valueOf(sel.getOrDefault("$action", "")) }))
        .map(p => (o, p))).headOption.orNull
    }
    // The path parameters of the slot's read and write, each holding the record's id.
    val placed = (point +: Option(writePoint).map(_._2).toSeq).flatMap(p => TestFeature.pathParams(p)).distinct
      .map(name => name -> "d1")

    def mock(): ProjectNameSDK = ProjectNameSDK.testSDK(om(
      "entity" -> om(ename -> om("d1" -> merge(om(placed*), om("id" -> "d1", "title" -> "t")))),
      "binary" -> om(ename -> om("d1" -> om((if ("" == slot) "$body" else slot) ->
        om("data" -> "0123456789", "type" -> "text/plain"))))), null)

    def call(c: ProjectNameSDK, opname: String, p: JMap[String, Object], headers: JMap[String, Object],
        body: Object = null, explain: JMap[String, Object] = null): Object = {
      val ent = c.getClass.getMethods.toSeq
        .filter(m => classOf[SdkEntity].isAssignableFrom(m.getReturnType) && 1 == m.getParameterCount)
        .map(m => m.invoke(c, Seq[Object](null)*).asInstanceOf[SdkEntity]).find(_.getName() == ename).get
      val req = om(placed*)
      if ("" != slot) req.put("$action", slot)
      val ctx = ctxOf(c, opname, "entity" -> ent, (if ("load" == opname) "reqmatch" else "reqdata") -> req,
        "ctrl" -> (if (explain == null) om() else om("explain" -> explain)))
      ctx.point = p
      val fetchdef = om("method" -> (if ("load" == opname) "GET" else "PUT"), "headers" -> headers)
      if (body != null) fetchdef.put("body", body)
      ctx.utility.fetcher(ctx, "http://mock/", fetchdef)
    }
    def get(c: ProjectNameSDK, hs: (String, Object)*): Object = call(c, "load", point, om(hs*))
    def body(res: Object): String = text(Option(Helpers.toMapAny(res).get("stream")).getOrElse(Helpers.toMapAny(res).get("body")))
    def add(name: String)(run: => Unit): CodecCase = CodecCase("store " + name, _ => run)

    val reads0 = Seq(
      add("a read answers the slot with its validators") {
        val res = get(mock())
        same("status", I(200), I(status(res)))
        same("body", "0123456789", body(res))
        same("length", "10", header(res, "content-length"))
        same("ranges", "bytes", header(res, "accept-ranges"))
        same("etag", I(34), I(header(res, "etag").length))
        check(header(res, "repr-digest").startsWith("sha-256=:"), header(res, "repr-digest"))
      },
      add("ranges") {
        val c = mock()
        for ((range, code, want, cr) <- Seq(("bytes=2-4", 206, "234", "bytes 2-4/10"), ("bytes=7-", 206, "789", "bytes 7-9/10"),
            ("bytes=-3", 206, "789", "bytes 7-9/10"), ("bytes=8-20", 206, "89", "bytes 8-9/10"),
            ("bytes=-20", 206, "0123456789", "bytes 0-9/10"), ("bytes=10-", 416, "", "bytes */10"),
            ("bytes=-0", 416, "", "bytes */10"), ("bytes=4-2", 200, "0123456789", ""),
            ("bytes=0-1,4-5", 200, "0123456789", ""))) {
          val res = get(c, "range" -> range)
          same(range + " status", I(code), I(status(res)))
          same(range + " body", want, body(res))
          same(range + " content-range", cr, header(res, "content-range"))
        }
      },
      add("conditions") {
        val c = mock()
        val etag = header(get(c), "etag")
        same("none-match", I(304), I(status(get(c, "if-none-match" -> etag))))
        same("none-match weak", I(304), I(status(get(c, "if-none-match" -> ("\"other\", W/" + etag)))))
        same("none-match other", I(200), I(status(get(c, "if-none-match" -> "\"other\""))))
        same("match other", I(412), I(status(get(c, "if-match" -> "\"other\""))))
        same("match", I(200), I(status(get(c, "if-match" -> etag))))
        same("match weak", I(412), I(status(get(c, "if-match" -> ("W/" + etag)))))
        same("if-range other", I(200), I(status(get(c, "range" -> "bytes=0-0", "if-range" -> "\"other\""))))
        same("if-range", I(206), I(status(get(c, "range" -> "bytes=0-0", "if-range" -> etag))))
      },
      add("a never-written slot and a missing record") {
        val c = ProjectNameSDK.testSDK(om("entity" -> om(ename -> om("d1" -> om("id" -> "d1")))), null)
        same("unwritten", I(404), I(status(get(c))))
        same("unwritten if-match *", I(404), I(status(get(c, "if-match" -> "*"))))
      },
      add("the debug view and explain describe, never copy") {
        val c = mock()
        val explain = om()
        call(c, "load", point, om(), explain = explain)
        val tf = c.features.toArray.toSeq.collectFirst { case t: TestFeature => t }.get
        val view = String.valueOf(tf.slots()) + String.valueOf(explain.get("test"))
        check(!view.contains("0123456789"), view)
        check(view.contains("size=10"), view)
      },
    )
    val writes = if (writePoint == null) Nil else Seq(
      add("writes and their conditions") {
        val c = mock()
        val (wop, wpoint) = writePoint
        val etag = header(get(c), "etag")
        same("match other", I(412), I(status(call(c, wop, wpoint, om("if-match" -> "\"other\""), "x".getBytes))))
        same("none-match *", I(412), I(status(call(c, wop, wpoint, om("if-none-match" -> "*"), "x".getBytes))))
        same("digest", I(400), I(status(call(c, wop, wpoint, om("repr-digest" -> "sha-256=:AAAA:"), "x".getBytes))))
        same("write", I(200), I(status(call(c, wop, wpoint, om("content-type" -> "image/png", "if-match" -> etag),
          Array[Byte](0, -1, 1)))))
        val res = get(c)
        same("read back", "\u0000ÿ\u0001", body(res))
        same("type", "image/png", header(res, "content-type"))
        check(etag != header(res, "etag"), "the etag did not change")
        val sum = java.util.Base64.getEncoder.encodeToString(java.security.MessageDigest.getInstance("SHA-256").digest("abc".getBytes))
        same("stream", I(200), I(status(call(c, wop, wpoint, om("repr-digest" -> ("sha-256=:" + sum + ":")), stream("abc".getBytes)))))
        same("stream read back", "abc", body(get(c)))
        val missing = ProjectNameSDK.testSDK(om("entity" -> om(ename -> om())), null)
        same("missing record", I(404), I(status(call(missing, wop, wpoint, om(), "x".getBytes))))
      },
    )
    // The first point of an op that has no action and answers a record rather than bytes or text.
    def plainPoint(n: String, opname: String): JMap[String, Object] = {
      val ops = Helpers.toMapAny(Helpers.toMapAny(entities.get(n)).get("op"))
      SdkCodecTestMain.reachable(n, ops, opname).find { p =>
        java.lang.Boolean.FALSE != p.get("active") &&
          (Helpers.toMapAny(p.get("select")) match { case null => true; case sel => sel.get("$action") == null }) &&
          (Helpers.toMapAny(p.get("response")) match {
            case null => true
            case rs => "raw" != rs.get("kind") })
      }.orNull
    }
    val creatable = entities.keySet().toArray(Array.empty[String]).sorted.find { n =>
      plainPoint(n, "create") != null && plainPoint(n, "load") != null
    }
    val created = creatable.toSeq.map(ename => add("a record created where nothing was seeded is kept") {
      val idName = "id"
      val c = ProjectNameSDK.testSDK(null, null)
      val ent = c.getClass.getMethods.toSeq
        .filter(m => classOf[SdkEntity].isAssignableFrom(m.getReturnType) && 1 == m.getParameterCount)
        .map(m => m.invoke(c, Seq[Object](null)*).asInstanceOf[SdkEntity]).find(_.getName() == ename).get
      val carried = new java.util.LinkedHashMap[String, Object](SdkCodecTestMain.params(plainPoint(ename, "load")))
      carried.remove(idName)
      val made = ent.create(merge(carried, merge(SdkCodecTestMain.params(plainPoint(ename, "create")), om("title" -> "kept"))), null)
        .asInstanceOf[SdkEntity]
      val id = Helpers.toMapAny(made.data()).get("id")
      val again = c.getClass.getMethods.toSeq
        .filter(m => classOf[SdkEntity].isAssignableFrom(m.getReturnType) && 1 == m.getParameterCount)
        .map(m => m.invoke(c, Seq[Object](null)*).asInstanceOf[SdkEntity]).find(_.getName() == ename).get
      again.load(merge(SdkCodecTestMain.params(plainPoint(ename, "load")), om(idName -> id)), null)
      same("title", "kept", Helpers.toMapAny(again.data()).get("title"))
    })
    reads0 ++ writes ++ created
  }

  // The join the client makes: a record that never holds a source.
  private def joinCases(): Seq[CodecCase] = {
    val entities = Helpers.toMapAny(Config.sharedConfig().get("entity"))
    def entityOf(c: ProjectNameSDK, ename: String): SdkEntity = c.getClass.getMethods.toSeq
      .filter(m => classOf[SdkEntity].isAssignableFrom(m.getReturnType) && 1 == m.getParameterCount)
      .map(m => m.invoke(c, Seq[Object](null)*).asInstanceOf[SdkEntity]).find(_.getName() == ename).get
    val record = Seq(CodecCase("joins G6 a record never holds a source", _ => {
      val ent = entityOf(live(), entities.keySet().toArray(Array.empty[String]).sorted.head)
      ent.data(om("title" -> "kept"))
      val err = refused(ent.data(om("title" -> "lost", "meta" -> om("file" -> BinarySource.bytes("x")))))
      same("code", "binary_source_refused", err.code)
      check(err.msg.contains("\"meta.file\""), err.msg)
      same("data", "{title=kept}", String.valueOf(ent.data()))
    }))
    record
  }

  def cases(): Seq[CodecCase] =
    storeCases() ++ originCases() ++ limitCases() ++ retryCases() ++ countCases() ++ validateCases() ++ joinCases()
}
