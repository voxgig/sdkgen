// The far ends of a file that goes by a link, on sockets of their own: the API that hands
// links out, and the storage that they lead to, which is another origin by its port.

import java.io.{BufferedInputStream, ByteArrayOutputStream, IOException, InputStream}
import java.net.{InetAddress, ServerSocket, Socket, SocketTimeoutException}
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.{HexFormat, Locale}
import java.util.concurrent.atomic.{AtomicInteger, AtomicLong}

final class LinkFar(hand: LinkFar.Answer, store: LinkFar.Answer) extends AutoCloseable {

  import LinkFar.{Answer, Req}

  private var listens = Vector.empty[ServerSocket]

  // What has come to each end since the plan, and what the plan has it do with the nth of that.
  private var handed = Vector.empty[Req]
  private var stored = Vector.empty[Req]
  private var hands = Map.empty[Int, Answer]
  private var holds = Map.empty[Int, Answer]

  // How many connections that were held have been let go by their client.
  private val left = new AtomicInteger()
  private var faults = Vector.empty[String]

  val api: String = listen(false)
  val far: String = listen(true)

  private def listen(stores: Boolean): String = {
    val server = new ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    listens = listens :+ server
    spawn {
      while (true) {
        val sock = server.accept()
        spawn { try take(sock, stores) finally sock.close() }
      }
    }
    "http://127.0.0.1:" + server.getLocalPort
  }

  // An end that is closed, or whose client has gone, is no fault.
  private def spawn(run: => Unit): Unit = {
    val thread = new Thread(() => try run catch { case _: Exception => () }, "far")
    thread.setDaemon(true)
    thread.start()
  }

  private def take(sock: Socket, stores: Boolean): Unit = {
    val req = new Req(sock, left)
    // Who leaves before its request is whole has asked nothing.
    if (!req.gone) {
      val file = stores || req.url.startsWith("/files/")
      val own = synchronized {
        if (file) stored = stored :+ req else handed = handed :+ req
        val (rules, came) = if (file) (holds, stored.size) else (hands, handed.size)
        rules.get(came).orElse(rules.get(0)).getOrElse(if (file) store else hand)
      }
      if (req.headers.contains("content-length") && req.headers.contains("transfer-encoding")) {
        wrong(req.method + " " + req.url + " states its length twice")
      }
      own(req)
    }
  }

  def wrong(what: String): Unit = synchronized { faults = faults :+ what }

  def wrong(): Seq[String] = synchronized(faults)

  def plan(): Unit = synchronized {
    handed = Vector.empty
    stored = Vector.empty
    left.set(0)
    hands = Map.empty
    holds = Map.empty
  }

  // Runs what is no part of a case: it gets the usual answers, and counts for nothing.
  def aside[T](run: => T): T = {
    val (ofHands, ofHolds) = synchronized((hands, holds))
    plan()
    val got = run
    plan()
    synchronized {
      hands = ofHands
      holds = ofHolds
    }
    got
  }

  def rule(stores: Boolean, nth: Int, answer: Answer): Unit = synchronized {
    if (stores) holds = holds.updated(nth, answer) else hands = hands.updated(nth, answer)
  }

  def asked(): Seq[Req] = synchronized(handed)

  def took(): Seq[Req] = synchronized(stored)

  def letGo(many: Int): Boolean = {
    FarSite.until(many <= left.get)
    many <= left.get
  }

  override def close(): Unit = listens.foreach(_.close())
}

object LinkFar {

  // What an end does with a request that has come to it.
  type Answer = Req => Unit

  // What ends the answer to a request that was taken, in place of the answer itself.
  type Ends = (Req, Int, Map[String, Any], Array[Byte]) => Unit

  val SIZE = 70000
  val HUGE: Int = 64 << 20
  val ETAG = "\"v1\""

  private val PIECE = 1 << 16

  // Of a body, what is kept beside its length and its digest.
  private val KEPT = 1 << 17

  // How far a long body goes between two looks at what the program holds.
  private val STRIDE = 16 << 20

  private val MOST = new AtomicLong()

  // A request as it came by its connection, whose body is read by what answers it.
  final class Req(sock: Socket, left: AtomicInteger) {
    private val input = new BufferedInputStream(sock.getInputStream)
    // Whether what was read last ended with its connection.
    @volatile var gone = false
    private val first = line().split(" ")
    val method: String = first(0)
    val url: String = first.lift(1).getOrElse("")

    private val lines = Iterator.continually(line()).takeWhile(!gone && _.nonEmpty)
      .map(one => one.takeWhile(_ != ':').toLowerCase(Locale.ROOT) -> one.dropWhile(_ != ':').drop(1).trim).toVector

    // Each header's name as often as it came, in lower case, and its value.
    val names: Seq[String] = lines.map(_._1)
    val headers: Map[String, String] = lines.toMap

    @volatile var body: Array[Byte] = Array.emptyByteArray
    @volatile var sum = ""
    @volatile var whole = false
    @volatile var size = -1L

    // Of the kind that a suite gives it, and how its answer ends where that is not usual.
    @volatile var role = ""
    @volatile var ends: Ends = null

    private val chunked = headers.get("transfer-encoding").exists("chunked".equalsIgnoreCase)

    // What is left of its body, or of a chunk of that.
    private var rest = headers.getOrElse("content-length", "0").toLong

    def text(): String = new String(body, StandardCharsets.ISO_8859_1)

    private def line(): String = {
      val out = new StringBuilder()
      var one = input.read()
      while (0 <= one && '\n' != one) {
        out.append(one.toChar)
        one = input.read()
      }
      gone = one < 0
      out.toString.trim
    }

    // The next piece of its body, or null at the end of that, and where its client has gone.
    def next(): Array[Byte] = {
      if (chunked && 0 == rest && !whole) {
        val stated = line()
        rest = if (stated.isEmpty) -1L else java.lang.Long.parseLong(stated, 16)
        if (0 == rest) line()
      }
      if (rest <= 0) {
        whole = 0 == rest
        return null
      }
      val buf = new Array[Byte](Math.min(PIECE.toLong, rest).toInt)
      val n = input.read(buf)
      rest = if (n < 0) -1L else rest - n
      if (chunked && 0 == rest) line()
      if (n < 0) null else buf.take(n)
    }

    def read(came: Array[Byte] => Unit = _ => ()): Unit = if (size < 0) {
      val hash = sha256()
      val kept = new ByteArrayOutputStream()
      var got = 0L
      try {
        var piece = next()
        while (piece != null) {
          hash.update(piece)
          came(piece)
          if (kept.size < KEPT) kept.write(piece)
          passed(got, got + piece.length)
          got += piece.length
          piece = next()
        }
      }
      catch { case _: IOException => whole = false }
      body = kept.toByteArray
      sum = got.toString + " " + hex(hash)
      size = got
    }

    def begin(status: Int, headers: Map[String, Any]): Unit = {
      val lines = (headers + ("connection" -> "close")).map { case (name, value) => name + ": " + value + "\r\n" }
      send(("HTTP/1.1 " + status + " X\r\n" + lines.mkString + "\r\n").getBytes(StandardCharsets.ISO_8859_1))
    }

    def send(bytes: Array[Byte]): Unit = {
      val out = sock.getOutputStream
      out.write(bytes)
      out.flush()
    }

    def reply(status: Int, headers: Map[String, Any], body: Array[Byte]): Unit = {
      read()
      if (ends != null) ends(this, status, headers, body)
      else {
        begin(status, (if (204 == status) Map.empty[String, Any] else Map[String, Any]("content-length" -> body.length)) ++ headers)
        send(body)
      }
    }

    def partial(): Unit = {
      begin(200, Map("content-length" -> SIZE, "etag" -> ETAG))
      send(file().take(1000))
    }

    def hold(): Unit = {
      sock.setSoTimeout(30000)
      val gone =
        try {
          while (0 <= input.read()) {}
          true
        }
        catch {
          case _: SocketTimeoutException => false
          case _: IOException => true
        }
      if (gone) left.incrementAndGet()
    }
  }

  val CUT: Answer = _.partial()
  val STALL: Answer = req => {
    req.partial()
    req.hold()
  }
  val WAIT: Answer = _.hold()
  val LOSE: Answer = _ => ()
  val HUGE_FILE: Answer = req => {
    req.begin(200, Map("content-length" -> HUGE))
    val all = pieces(HUGE.toLong)
    for (at <- 0 until HUGE by PIECE) {
      if (0 == at % STRIDE) look()
      req.send(all.readNBytes(PIECE))
    }
    look()
  }

  def say(status: Int, headers: (String, Any)*): Answer = says(status, headers.toMap, "")

  def says(status: Int, headers: Map[String, Any], body: String): Answer =
    _.reply(status, headers, body.getBytes(StandardCharsets.UTF_8))

  // Each of these comes before another answer.
  def read(next: Answer): Answer = req => {
    req.read()
    next(req)
  }

  def bite(next: Answer): Answer = req => {
    req.next()
    next(req)
  }

  def after(ms: Long, next: Answer): Answer = req => {
    Thread.sleep(ms)
    next(req)
  }

  def file(size: Int = SIZE): Array[Byte] =
    CorpusCase.bytesOf(SdkTestSupport.om(), SdkTestSupport.om("size" -> SdkTestSupport.I(size)))

  // The same bytes, made as they are read.
  def pieces(size: Long): InputStream = {
    val block = file(PIECE)
    new InputStream {
      private var at = 0L

      override def read(): Int = {
        val one = new Array[Byte](1)
        if (read(one, 0, 1) < 0) -1 else one(0) & 255
      }

      override def read(buf: Array[Byte], off: Int, len: Int): Int = {
        val from = (at % PIECE).toInt
        val n = Seq(len.toLong, (PIECE - from).toLong, size - at).min.toInt
        if (n <= 0) (if (0 == len) 0 else -1)
        else {
          System.arraycopy(block, from, buf, off, n)
          at += n
          n
        }
      }
    }
  }

  // A file by its length and digest, which a failure shows in place of it.
  def sum(input: InputStream): String = {
    val hash = sha256()
    val buf = new Array[Byte](PIECE)
    var size = 0L
    try {
      var n = input.read(buf)
      while (0 <= n) {
        hash.update(buf, 0, n)
        size += n
        n = input.read(buf)
      }
    }
    finally input.close()
    size.toString + " " + hex(hash)
  }

  def sum(file: Array[Byte]): String = {
    val hash = sha256()
    hash.update(file)
    file.length.toString + " " + hex(hash)
  }

  def sha256(): MessageDigest = MessageDigest.getInstance("SHA-256")

  def hex(hash: MessageDigest): String = HexFormat.of().formatHex(hash.digest())

  // The least of some looks, since other threads leave garbage between the two lines.
  private def held(): Long = Seq.fill(3) {
    System.gc()
    Runtime.getRuntime.totalMemory() - Runtime.getRuntime.freeMemory()
  }.min

  def look(): Unit = {
    val now = held()
    MOST.accumulateAndGet(now, (a, b) => Math.max(a, b))
  }

  // A long body has come from one place to another: looks where it is time to.
  def passed(from: Long, to: Long): Unit = if (from / STRIDE < to / STRIDE) look()

  // The most that was held while it ran, at each place of a long body where an end looked.
  def heldBy(run: => Unit): Long = {
    MOST.set(0)
    val from = held()
    run
    if (0 == MOST.get) throw new IllegalStateException("no end had a body long enough to look at")
    MOST.get - from
  }
}
