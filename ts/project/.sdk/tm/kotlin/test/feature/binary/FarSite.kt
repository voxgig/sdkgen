package KOTLINPACKAGE.sdktest

// What a case has whose file goes to far ends on sockets of their own: the ends, a
// directory, a signal that it gives a call up by, and what it makes and looks at.

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.TestFeature
import KOTLINPACKAGE.sdktest.CorpusCase.suite

// What Java's own HTTP client adds to a request.
private val PLATFORM = listOf("accept-encoding", "connection", "host", "http2-settings", "upgrade", "user-agent")

private val STAGES = listOf("PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult", "PreDone")

/** The transport, as a program's own wrapper of it has that. */
internal typealias Fetch = (Context, String, MutableMap<String, Any?>) -> Any?

internal abstract class FarSite : AutoCloseable {

  val far = LinkFar({ hand(it) }, { keep(it) })
  val dir: Path = suite.tmpdir()
  var signal = CompletableFuture<Void?>()

  // What the API does with a request, and the storage, where no plan has another answer.
  protected abstract fun hand(req: LinkFar.Req)

  protected abstract fun keep(req: LinkFar.Req)

  override fun close() = this.far.close()

  // The caller's signal is set, and then comes another answer.
  fun signalled(next: Answer): Answer = {
    giveUp()
    next(it)
  }

  // The same, where the signal comes a while after.
  fun soon(next: Answer): Answer = {
    this.signal.completeOnTimeout(null, 100, TimeUnit.MILLISECONDS)
    next(it)
  }

  fun giveUp() {
    this.signal.complete(null)
  }

  fun ctrl(): MutableMap<String, Any?> = linkedMapOf("signal" to this.signal)

  fun sources(client: ProjectNameSDK, file: ByteArray): List<Source> {
    val out = mutableListOf(Source("bytes", true, true) { file },
      Source("typed bytes", true, true) { client.binary.bytes(file, mapOf("type" to "audio/x-take")) })
    if (suite.has("fs")) {
      val path = Files.write(this.dir.resolve("take.wav"), file)
      out.add(Source("a path", true, true) { client.binary.path(path) })
    }
    if (suite.has("stream")) {
      out.add(Source("a stream of its size", false, true) {
        client.binary.stream(ByteArrayInputStream(file), mapOf("size" to file.size))
      })
      out.add(Source("a stream", false, false) {
        client.binary.stream(Let(file.copyOf(9), file.copyOfRange(9, file.size)))
      })
    }
    return out
  }

  // A file of 64 MB on the disk.
  fun huge(): Path = this.dir.resolve("huge.wav").also { path ->
    Files.newOutputStream(path).use { LinkFar.pieces(LinkFar.HUGE.toLong()).copyTo(it) }
  }

  /** A thing that holds a file: whether it can be sent again, and states a length. */
  class Source(val name: String, val again: Boolean, val sized: Boolean, val make: () -> Any)

  /** A stream of these pieces, in which a call makes its piece and an error ends it. */
  class Let(vararg pieces: Any) : InputStream() {
    private val pieces = ArrayDeque(pieces.toList())
    private var now = nullInputStream()

    @Volatile var closed = false

    override fun read(): Int {
      val one = ByteArray(1)
      return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 255
    }

    override fun read(buf: ByteArray, off: Int, len: Int): Int {
      var n = this.now.read(buf, off, len)
      while (n < 0 && this.pieces.isNotEmpty()) {
        var next: Any? = this.pieces.removeFirst()
        if (next is Function0<*>) next = next()
        if (next is IOException) throw next
        this.now = ByteArrayInputStream(next as? ByteArray ?: next.toString().toByteArray())
        n = this.now.read(buf, off, len)
      }
      return n
    }

    override fun close() {
      this.closed = true
    }
  }

  companion object {
    const val CANARY = CorpusWire.CANARY

    // Gives on a token with something else in the place of each member: what refuses that is
    // an error of the SDK's. An immutable list of Java's own cannot be asked for a null.
    fun spoils(token: Map<String, Any?>, use: (Map<String, Any?>) -> Unit) {
      for (name in token.keys) {
        for (other in listOf(null, 7, -1.5, true, "take", java.util.List.of(1), java.util.Map.of("a", 1))) {
          try {
            use(token + (name to other))
          } catch (err: SdkError) {
            assertFalse(err.code.isEmpty(), "$name as $other: ${err.message}")
          } catch (err: RuntimeException) {
            throw AssertionError("$name as $other: $err", err)
          }
        }
      }
    }

    // A client that tells each stage of a call before its features see it.
    fun hooked(client: ProjectNameSDK, saw: (String, Context) -> Unit): ProjectNameSDK {
      val utility = client.getRootCtx().utility!!
      val hook = utility.featureHook
      utility.featureHook = { ctx, name ->
        if (name in STAGES) saw(name, ctx)
        hook(ctx, name)
      }
      return client
    }

    // A wrapper of the program's own around the transport that it is given.
    fun wrapped(client: ProjectNameSDK, wrap: (Fetch, Context, String, MutableMap<String, Any?>) -> Any?):
      ProjectNameSDK {
      val utility = client.getRootCtx().utility!!
      val fetch = utility.fetcher
      utility.fetcher = { ctx, url, def -> wrap({ c, u, d -> fetch(c, u, d) }, ctx, url, def) }
      return client
    }

    fun mock(client: ProjectNameSDK): TestFeature = client.features.first { it is TestFeature } as TestFeature

    // Waits for what goes on beside a call that is over.
    fun until(done: () -> Boolean) {
      var i = 0
      while (i++ < 2000 && !done()) Thread.sleep(10)
    }

    // What calls answer that go at the same time, each in a thread of its own.
    fun atOnce(calls: List<() -> Any?>): List<Any?> = calls.map { call ->
      val answer = CompletableFuture<Any?>()
      Thread {
        try {
          answer.complete(call())
        } catch (err: Throwable) {
          answer.completeExceptionally(err)
        }
      }.start()
      answer
    }.map {
      try {
        it.get()
      } catch (err: ExecutionException) {
        throw err.cause ?: err
      }
    }

    // A request at the storage has these headers and those of Java's client, each once, and
    // nothing of the SDK's client.
    fun bare(req: LinkFar.Req, vararg names: String) {
      // Before Java 19 its client states the length of a GET, which is 0.
      val stated = if ("GET" == req.method && Runtime.version().feature() < 19) listOf("content-length") else listOf()
      assertEquals(listOf<String>(), req.names - (PLATFORM + names + stated).toSet())
      assertEquals(req.names.distinct(), req.names)
      assertFalse(CANARY in req.url + req.headers, req.url + req.headers)
    }
  }
}
