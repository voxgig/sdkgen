package KOTLINPACKAGE.sdktest

// The transport of a shared case: what it holds each request against, and how it
// answers it.

import java.io.ByteArrayInputStream
import java.io.InputStream
import java.util.Base64
import java.util.concurrent.CancellationException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.function.Supplier

import KOTLINPACKAGE.sdktest.CorpusCase.Got
import KOTLINPACKAGE.sdktest.CorpusCase.bytesOf
import KOTLINPACKAGE.sdktest.CorpusCase.count
import KOTLINPACKAGE.sdktest.CorpusCase.differs
import KOTLINPACKAGE.sdktest.CorpusCase.misses
import KOTLINPACKAGE.sdktest.CorpusCase.signature
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusCase.text
import KOTLINPACKAGE.utility.Json

private val TRANSPORT_HEADERS = setOf("accept", "accept-encoding", "connection", "content-length",
  "host", "user-agent")

@Suppress("UNCHECKED_CAST")
internal abstract class CorpusWire(val kase: Map<String, Any?>) {

  companion object {
    // The client's own secrets, and what the signature of every link begins with.
    const val CANARY = "canary-t7Yh3Kq9"
    const val KEY = "cred-t5Rw8Zp1"
    const val SECRET = "cred-u6Sx9Aq2"
    const val COOKIE = "sid-w5Nc8Jd2"
    val OWN = listOf(KEY, SECRET, Base64.getEncoder().encodeToString("$KEY:$SECRET".toByteArray()), COOKIE)
    val STEM = signature(0).dropLast(1)
  }

  // What of the client's own the API was sent first, as it is then to be each time.
  private var own: String? = null

  // What a step has yet to send, and the number of the step and of its request. An
  // attempt that its call has given up on may go on beside the next.
  private var wire = mutableListOf<Any?>()
  private var step = 0
  private var request = 0
  val lines = StringBuffer()
  private val found = mutableListOf<String>()

  // Holds a request against the one expected, and says whether it leaves the API's origin.
  abstract fun check(want: Map<String, Any?>, got: Got): Boolean

  abstract fun reply(req: Map<String, Any?>, res: Map<String, Any?>, got: Got): Map<String, Any?>

  @Synchronized
  fun note(kind: String, whats: List<String>) {
    whats.forEach { this.found.add("$kind: step ${this.step} request ${this.request}: $it") }
  }

  @Synchronized
  fun found(): List<String> = this.found.toList()

  @Synchronized
  fun left(): Int = this.wire.size

  // The requests that the step is to send, with their answers.
  @Synchronized
  fun expect(wire: List<Any?>) {
    this.wire = wire.toMutableList()
  }

  @Synchronized
  fun next(wire: List<Any?>) {
    this.step++
    this.request = 0
    expect(wire)
  }

  // Holds what a request carries against the case. A bare one has nothing of the client's,
  // and no header that neither the case names nor a transport adds.
  private fun checkCarried(want: Map<String, Any?>, got: Got, bare: Boolean) {
    note("wire", differs(got.headers, suite.sub(want, "headers"), "its header"))
    val length = got.body.size.toString()
    note("wire", differs(got.headers["content-length"] ?: length, length, "its length"))
    val all = got.url + "\n" + text(got.headers) + "\n" + String(got.body, Charsets.ISO_8859_1)
    note("wire", misses(all, want["has"], want["lacks"], "it"))
    val secrets = OWN + CANARY
    if (!bare) {
      val own = secrets.filter { it in all }.toString()
      val first = this.own ?: own.also { this.own = it }
      note("wire", differs(got.headers, mapOf("x-canary" to CANARY), "its header"))
      note("wire", differs(own, first, "what it has of the client"))
      return
    }
    note("bare", (got.headers.keys - TRANSPORT_HEADERS - suite.sub(want, "headers").keys)
      .map { "it has a header that no one stated: $it" })
    note("bare", misses(all, null, secrets, "it"))
  }

  // The transport of a case: holds each request against the next one expected, and answers it.
  fun answer(url: String, def: Map<String, Any?>): Any? {
    val next = synchronized(this) {
      this.request++
      this.wire.removeFirstOrNull()
    }
    val headers = lowered(def)
    val got = Got(url, (def["method"] ?: "GET").toString().uppercase(), headers, sent(def["body"]))
    if ("bare" == this.kase["control"]) headers["x-added"] = CANARY
    if (next == null) {
      note("wire", listOf("it is one more than the case has: " + got.method + " " + url))
      throw IllegalStateException("the case answers no such request")
    }
    val req = suite.sub(next, "req")
    val res = suite.sub(next, "res")
    val bare = sure { check(req, got).also { checkCarried(req, got, it) } }
    // A late answer comes to no call that has been given up on.
    res["delay"]?.let { late(count(it), def["signal"]) }
    if (true == res["lost"]) throw IllegalStateException("the connection was lost")
    return sure {
      val said = reply(req, res, got)
      answered(said, bytesOf(this.kase, said["body"]), bare)
    }
  }

  // A fault of the runner's own, which an SDK would take for a lost request.
  private fun <T> sure(run: () -> T): T = try {
    run()
  } catch (err: Throwable) {
    note("wire", listOf("the runner failed: " + CorpusCase.quoted(err)))
    throw err
  }

  private fun sent(body: Any?): ByteArray = when (body) {
    is InputStream -> body.use { it.readAllBytes() }
    is ByteArray -> body
    else -> (body?.toString() ?: "").toByteArray()
  }

  private fun lowered(of: Map<String, Any?>): MutableMap<String, Any?> = suite.sub(of, "headers").entries
    .associateTo(linkedMapOf()) { it.key.lowercase() to it.value.toString() }

  private fun late(ms: Long, signal: Any?) {
    try {
      (signal as? Future<*> ?: CompletableFuture<Any?>()).get(ms, TimeUnit.MILLISECONDS)
    } catch (err: TimeoutException) {
      return
    }
    throw CancellationException("the call was given up on")
  }

  // The transport reads what the API answers as text, and hands on any other body unread.
  private fun answered(said: Map<String, Any?>, body: ByteArray, bare: Boolean): Map<String, Any?> {
    val status = said["status"]?.let { count(it).toInt() } ?: 200
    val headers = lowered(said)
    val out = linkedMapOf<String, Any?>("status" to status,
      "statusText" to (if (200 == status) "OK" else "Status $status"), "headers" to headers)
    if (body.isEmpty()) return out
    if (bare || ("json" !in headers["content-type"].toString() && status < 300)) {
      out["body"] = ByteArrayInputStream(body)
      return out
    }
    val text = String(body)
    val parsed = Json.parseOrNull(text)
    out["body"] = text
    out["json"] = Supplier<Any?> { parsed }
    out["unreadable"] = parsed == null
    return out
  }
}
