package KOTLINPACKAGE.sdktest

// The far ends of a file that goes by a link, on sockets of their own: the API that hands
// links out, and the storage that they lead to, which is another origin by its port.

import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.util.HexFormat
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

private const val PIECE = 1 shl 16

// Of a body, what is kept beside its length and its digest.
private const val KEPT = 1 shl 17

// How far a long body goes between two looks at what the program holds.
private const val STRIDE = 16 shl 20

private val MOST = AtomicLong()

/** What an end does with a request that has come to it. */
internal typealias Answer = (LinkFar.Req) -> Unit

/** What ends the answer to a request that was taken, in place of the answer itself. */
internal typealias Ends = (LinkFar.Req, Int, Map<String, Any?>, ByteArray) -> Unit

internal class LinkFar(private val hand: Answer, private val store: Answer) : AutoCloseable {

  private val listens = mutableListOf<ServerSocket>()

  // What has come to each end since the plan, and what the plan has it do with the nth of that.
  private val asked = mutableListOf<Req>()
  private val took = mutableListOf<Req>()
  private var hands = mutableMapOf<Int, Answer>()
  private var holds = mutableMapOf<Int, Answer>()

  // How many connections that were held have been let go by their client.
  private val left = AtomicInteger()
  private val wrong = mutableListOf<String>()

  val api = listen(false)
  val far = listen(true)

  private fun listen(stores: Boolean): String {
    val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    this.listens.add(server)
    spawn {
      while (true) {
        val sock = server.accept()
        spawn { sock.use { take(it, stores) } }
      }
    }
    return "http://127.0.0.1:" + server.localPort
  }

  // An end that is closed, or whose client has gone, is no fault.
  private fun spawn(run: () -> Unit) {
    val thread = Thread({
      try {
        run()
      } catch (err: Exception) {
        // It has answered what it could.
      }
    }, "far")
    thread.isDaemon = true
    thread.start()
  }

  private fun take(sock: Socket, stores: Boolean) {
    val req = Req(sock)
    // Who leaves before its request is whole has asked nothing.
    if (req.gone) return
    val file = stores || req.url.startsWith("/files/")
    val own = synchronized(this) {
      val came = if (file) this.took else this.asked
      came.add(req)
      val rules = if (file) this.holds else this.hands
      rules[came.size] ?: rules[0] ?: if (file) this.store else this.hand
    }
    if (req.headers.containsKey("content-length") && req.headers.containsKey("transfer-encoding")) {
      wrong(req.method + " " + req.url + " states its length twice")
    }
    own(req)
  }

  @Synchronized
  fun wrong(what: String) {
    this.wrong.add(what)
  }

  @Synchronized
  fun wrong(): List<String> = this.wrong.toList()

  @Synchronized
  fun plan() {
    this.asked.clear()
    this.took.clear()
    this.left.set(0)
    this.hands = mutableMapOf()
    this.holds = mutableMapOf()
  }

  // Runs what is no part of a case: it gets the usual answers, and counts for nothing.
  fun aside(run: () -> Unit) {
    val (hands, holds) = this.hands to this.holds
    plan()
    run()
    plan()
    this.hands = hands
    this.holds = holds
  }

  @Synchronized
  fun rule(stores: Boolean, nth: Int, answer: Answer) {
    (if (stores) this.holds else this.hands)[nth] = answer
  }

  @Synchronized
  fun asked(): List<Req> = this.asked.toList()

  @Synchronized
  fun took(): List<Req> = this.took.toList()

  fun letGo(many: Int): Boolean {
    FarSite.until { many <= this.left.get() }
    return many <= this.left.get()
  }

  override fun close() = this.listens.forEach { it.close() }

  /** A request as it came by its connection, whose body is read by what answers it. */
  inner class Req(private val sock: Socket) {
    private val input = BufferedInputStream(sock.getInputStream())
    val method: String
    val url: String

    // Whether what was read last ended with its connection.
    var gone = false
      private set

    // Each header's name as often as it came, in lower case, and its value.
    val names = mutableListOf<String>()
    val headers = linkedMapOf<String, String>()

    @Volatile var body = ByteArray(0)
    @Volatile var sum = ""
    @Volatile var whole = false
    @Volatile var size = -1L

    // Of the kind that a suite gives it, and how its answer ends where that is not usual.
    @Volatile var role = ""
    @Volatile var ends: Ends? = null

    private val chunked: Boolean

    // What is left of its body, or of a chunk of that.
    private var rest: Long

    init {
      val first = line().split(" ")
      this.method = first[0]
      this.url = first.getOrElse(1) { "" }
      generateSequence { line().takeUnless { this.gone || it.isEmpty() } }.forEach { line ->
        val name = line.substringBefore(':').lowercase()
        this.names.add(name)
        this.headers[name] = line.substringAfter(':').trim()
      }
      this.chunked = "chunked".equals(this.headers["transfer-encoding"], true)
      this.rest = (this.headers["content-length"] ?: "0").toLong()
    }

    fun text(): String = String(this.body, Charsets.ISO_8859_1)

    private fun line(): String {
      val out = StringBuilder()
      var one = this.input.read()
      while (0 <= one && '\n'.code != one) {
        out.append(one.toChar())
        one = this.input.read()
      }
      this.gone = one < 0
      return out.toString().trim()
    }

    // The next piece of its body, or null at the end of that, and where its client has gone.
    fun next(): ByteArray? {
      if (this.chunked && 0L == this.rest && !this.whole) {
        this.rest = line().ifEmpty { "-1" }.toLong(16)
        if (0L == this.rest) line()
      }
      if (this.rest <= 0) {
        this.whole = 0L == this.rest
        return null
      }
      val buf = ByteArray(minOf(PIECE.toLong(), this.rest).toInt())
      val n = this.input.read(buf)
      this.rest = if (n < 0) -1 else this.rest - n
      if (this.chunked && 0L == this.rest) line()
      return if (n < 0) null else buf.copyOf(n)
    }

    fun read(came: (ByteArray) -> Unit = {}) {
      if (0 <= this.size) return
      val hash = sha256()
      val kept = ByteArrayOutputStream()
      var size = 0L
      try {
        var piece = next()
        while (piece != null) {
          hash.update(piece)
          came(piece)
          if (kept.size() < KEPT) kept.write(piece)
          passed(size, size + piece.size)
          size += piece.size
          piece = next()
        }
      } catch (gone: IOException) {
        this.whole = false
      }
      this.body = kept.toByteArray()
      this.sum = "$size " + hex(hash)
      this.size = size
    }

    fun begin(status: Int, headers: Map<String, Any?>) {
      val lines = (headers + ("connection" to "close")).map { (name, value) -> "$name: $value\r\n" }
      send(("HTTP/1.1 $status X\r\n" + lines.joinToString("") + "\r\n").toByteArray(Charsets.ISO_8859_1))
    }

    fun send(bytes: ByteArray) {
      val out = this.sock.getOutputStream()
      out.write(bytes)
      out.flush()
    }

    fun reply(status: Int, headers: Map<String, Any?>, body: ByteArray) {
      read()
      val ends = this.ends
      if (ends != null) return ends(this, status, headers, body)
      begin(status, (if (204 == status) mapOf() else mapOf("content-length" to body.size)) + headers)
      send(body)
    }

    fun partial() {
      begin(200, mapOf("content-length" to SIZE, "etag" to ETAG))
      send(file().copyOf(1000))
    }

    fun hold() {
      this.sock.soTimeout = 30000
      try {
        while (0 <= this.input.read()) continue
      } catch (err: SocketTimeoutException) {
        return
      } catch (gone: IOException) {
        // Let go of as an end is.
      }
      this@LinkFar.left.incrementAndGet()
    }
  }

  companion object {
    const val SIZE = 70000
    const val HUGE = 64 shl 20
    const val ETAG = "\"v1\""

    val CUT: Answer = { it.partial() }
    val STALL: Answer = {
      it.partial()
      it.hold()
    }
    val WAIT: Answer = { it.hold() }
    val LOSE: Answer = {}
    val HUGE_FILE: Answer = { req ->
      req.begin(200, mapOf("content-length" to HUGE))
      val all = pieces(HUGE.toLong())
      for (at in 0 until HUGE step PIECE) {
        if (0 == at % STRIDE) look()
        req.send(all.readNBytes(PIECE))
      }
      look()
    }

    fun say(status: Int, vararg headers: Pair<String, Any?>): Answer = says(status, mapOf(*headers), "")

    fun says(status: Int, headers: Map<String, Any?>, body: String): Answer =
      { it.reply(status, headers, body.toByteArray()) }

    // Each of these comes before another answer.
    fun read(next: Answer): Answer = {
      it.read()
      next(it)
    }

    fun bite(next: Answer): Answer = {
      it.next()
      next(it)
    }

    fun after(ms: Long, next: Answer): Answer = {
      Thread.sleep(ms)
      next(it)
    }

    fun file(size: Int = SIZE): ByteArray = CorpusCase.bytesOf(mapOf(), mapOf("size" to size))

    // The same bytes, made as they are read.
    fun pieces(size: Long): InputStream {
      val block = file(PIECE)
      return object : InputStream() {
        private var at = 0L

        override fun read(): Int {
          val one = ByteArray(1)
          return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 255
        }

        override fun read(buf: ByteArray, off: Int, len: Int): Int {
          val from = (this.at % PIECE).toInt()
          val n = minOf(len.toLong(), (PIECE - from).toLong(), size - this.at).toInt()
          if (n <= 0) return if (0 == len) 0 else -1
          block.copyInto(buf, off, from, from + n)
          this.at += n
          return n
        }
      }
    }

    // A file by its length and digest, which a failure shows in place of it.
    fun sum(input: InputStream): String {
      val hash = sha256()
      var size = 0L
      val buf = ByteArray(PIECE)
      input.use {
        var n = it.read(buf)
        while (0 <= n) {
          hash.update(buf, 0, n)
          size += n
          n = it.read(buf)
        }
      }
      return "$size " + hex(hash)
    }

    fun sum(file: ByteArray): String = file.size.toString() + " " + hex(sha256().apply { update(file) })

    fun sha256(): MessageDigest = MessageDigest.getInstance("SHA-256")

    private fun hex(hash: MessageDigest): String = HexFormat.of().formatHex(hash.digest())

    // The least of some looks, since other threads leave garbage between the two lines.
    private fun held(): Long = (1..3).minOf {
      System.gc()
      Runtime.getRuntime().run { totalMemory() - freeMemory() }
    }

    fun look() {
      MOST.accumulateAndGet(held(), ::maxOf)
    }

    // A long body has come from one place to another: looks where it is time to.
    fun passed(from: Long, to: Long) {
      if (from / STRIDE < to / STRIDE) look()
    }

    // The most that was held while it ran, at each place of a long body where an end looked.
    fun heldBy(run: () -> Unit): Long {
      MOST.set(0)
      val from = held()
      run()
      check(0L != MOST.get()) { "no end had a body long enough to look at" }
      return MOST.get() - from
    }
  }
}
