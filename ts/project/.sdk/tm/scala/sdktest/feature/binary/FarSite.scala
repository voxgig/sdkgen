// What a case has whose file goes to far ends on sockets of their own: the ends, a
// directory, a signal that it gives a call up by, and what it makes and looks at.

import java.io.{ByteArrayInputStream, IOException, InputStream}
import java.nio.charset.StandardCharsets
import java.nio.file.{Files, Path}
import java.util.{Map => JMap}
import java.util.concurrent.{CompletableFuture, ExecutionException, TimeUnit}

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{Context, ProjectNameSDK, SdkError}
import SCALAPACKAGE.feature.TestFeature

abstract class FarSite extends AutoCloseable {

  import FarSite.{Let, Source}
  import LinkFar.Answer
  import SdkTestSupport.om

  val far = new LinkFar(req => hand(req), req => keep(req))
  val dir: Path = SdkBinaryTestMain.tmpdir()
  @volatile var signal = new CompletableFuture[Object]()

  // What the API does with a request, and the storage, where no plan has another answer.
  def hand(req: LinkFar.Req): Unit

  def keep(req: LinkFar.Req): Unit

  override def close(): Unit = far.close()

  // The caller's signal is set, and then comes another answer.
  def signalled(next: Answer): Answer = req => {
    giveUp()
    next(req)
  }

  // The same, where the signal comes a while after.
  def soon(next: Answer): Answer = req => {
    signal.completeOnTimeout(null, 100, TimeUnit.MILLISECONDS)
    next(req)
  }

  def giveUp(): Unit = signal.complete(null)

  def ctrl(): JMap[String, Object] = om("signal" -> signal)

  def sources(client: ProjectNameSDK, file: Array[Byte]): Seq[Source] = {
    val held = Seq(Source("bytes", true, true, () => file),
      Source("typed bytes", true, true, () => client.binary.bytes(file, mediaType = "audio/x-take")))
    val onDisk = if (!SdkBinaryTestMain.has("fs")) Nil else {
      val path = Files.write(dir.resolve("take.wav"), file).toString
      Seq(Source("a path", true, true, () => client.binary.path(path)))
    }
    val streams = if (!SdkBinaryTestMain.has("stream")) Nil else Seq(
      Source("a stream of its size", false, true,
        () => client.binary.stream(new ByteArrayInputStream(file), size = file.length.toLong)),
      Source("a stream", false, false, () => client.binary.stream(new Let(file.take(9), file.drop(9)))))
    held ++ onDisk ++ streams
  }

  // A file of 64 MB on the disk.
  def huge(): String = {
    val path = dir.resolve("huge.wav")
    val out = Files.newOutputStream(path)
    try LinkFar.pieces(LinkFar.HUGE.toLong).transferTo(out) finally out.close()
    path.toString
  }
}

object FarSite {

  import LinkFar.{file, heldBy, sum}
  import SdkTestSupport.{B, I, om}

  // The transport, as a program's own wrapper of it has that.
  type Fetch = (Context, String, JMap[String, Object]) => Object

  // A thing that holds a file: whether it can be sent again, and states a length.
  final case class Source(name: String, again: Boolean, sized: Boolean, make: () => Object)

  // A stream of these pieces, in which a call makes its piece and an error ends it.
  final class Let(given0: Any*) extends InputStream {
    private val pieces = given0.iterator
    private var now: InputStream = InputStream.nullInputStream()

    @volatile var closed = false

    override def read(): Int = {
      val one = new Array[Byte](1)
      if (read(one, 0, 1) < 0) -1 else one(0) & 255
    }

    override def read(buf: Array[Byte], off: Int, len: Int): Int = {
      var n = now.read(buf, off, len)
      while (n < 0 && pieces.hasNext) {
        now = new ByteArrayInputStream(made(pieces.next()))
        n = now.read(buf, off, len)
      }
      n
    }

    private def made(piece: Any): Array[Byte] = piece match {
      case call: Function0[_] => made(call())
      case err: IOException => throw err
      case raw: Array[Byte] => raw
      case text => String.valueOf(text).getBytes(StandardCharsets.UTF_8)
    }

    override def close(): Unit = closed = true
  }

  // A case that this SDK has nothing for.
  final class Skipped(why: String) extends RuntimeException(why)

  private val STAGES = Set("PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult", "PreDone")

  // What Java's own HTTP client adds to a request.
  private val PLATFORM = Set("accept-encoding", "connection", "host", "http2-settings", "upgrade", "user-agent")

  def expect(want: Any, got: Any, what: => Any = ""): Unit =
    if (want != got) throw new AssertionError(s"$what: expected $want, got $got")

  def sure(holds: Boolean, what: => Any = ""): Unit = if (!holds) throw new AssertionError(String.valueOf(what))

  def refused(code: String)(run: => Any): SdkError = {
    val err = SdkBinaryTestMain.refused(run)
    expect(code, err.code, err.getMessage)
    err
  }

  def num(said: Any): Long = said.asInstanceOf[java.lang.Number].longValue

  def whole(): String = sum(file())

  def sumAt(path: Path): String = sum(Files.newInputStream(path))

  // What holds the whole of a file of 64 MB fails here.
  def little(what: String)(run: => Any): Unit = {
    val held = heldBy { run }
    sure(held < (16L << 20), what + " held " + held)
  }

  def onProgress(seen: JMap[String, Object] => Unit): JMap[String, Object] = om("progress" -> seen)

  // Gives on a token with something else in the place of each member: what refuses that is
  // an error of the SDK's.
  def spoils(token: JMap[String, Object])(use: JMap[String, Object] => Any): Unit = {
    val others = Seq[Object](null, I(7), java.lang.Double.valueOf(-1.5), B(true), "take", java.util.List.of(I(1)),
      JMap.of("a", I(1)))
    for (name <- token.keySet.asScala.toSeq; other <- others) {
      val as = name + " as " + other + ": "
      try use(CorpusCase.merged(token, om(name -> other)))
      catch {
        case err: SdkError => sure(err.code.nonEmpty, as + err.getMessage)
        case err: RuntimeException => throw new AssertionError(as + err, err)
      }
    }
  }

  // Runs the cases of a block that this SDK is not lacking anything for, says what became
  // of each, and answers whether all is well.
  def runBlock(block: String, lacking: String, cases: => Seq[(String, () => Unit)]): Boolean = {
    var ran = 0
    var failed = 0
    if (lacking != null) println("binary: " + block + " skipped, " + lacking)
    else for ((name, run) <- cases) {
      try {
        run()
        ran += 1
        println("ok " + name)
      }
      catch {
        case skip: Skipped => println("skip " + name + ": " + skip.getMessage)
        case err: Throwable =>
          ran += 1
          failed += 1
          println("FAILED " + name + ": " + CorpusCase.quoted(err))
      }
    }
    println("binary: " + block + " ran " + ran + " case(s), " + failed + " failed")
    0 == failed
  }

  // A client that tells each stage of a call before its features see it.
  def hooked(client: ProjectNameSDK)(saw: (String, Context) => Unit): ProjectNameSDK = {
    val utility = client.getRootCtx().utility
    val hook = utility.featureHook
    utility.featureHook = (ctx, name) => {
      if (STAGES(name)) saw(name, ctx)
      hook(ctx, name)
    }
    client
  }

  // A wrapper of the program's own around the transport that it is given.
  def wrapped(client: ProjectNameSDK)(wrap: (Fetch, Context, String, JMap[String, Object]) => Object): ProjectNameSDK = {
    val utility = client.getRootCtx().utility
    val fetch = utility.fetcher
    utility.fetcher = (ctx, url, fetchdef) => wrap((c, u, d) => fetch(c, u, d), ctx, url, fetchdef)
    client
  }

  def mock(client: ProjectNameSDK): TestFeature =
    client.features.asScala.collectFirst { case one: TestFeature => one }.get

  // Waits for what goes on beside a call that is over.
  def until(done: => Boolean): Unit = {
    var i = 0
    while (i < 2000 && !done) {
      Thread.sleep(10)
      i += 1
    }
  }

  // What calls answer that go at the same time, each in a thread of its own.
  def atOnce[T](calls: Seq[() => T]): Seq[T] = calls.map { call =>
    val answer = new CompletableFuture[T]()
    new Thread(() => {
      try answer.complete(call()) catch { case err: Throwable => answer.completeExceptionally(err) }
      ()
    }).start()
    answer
  }.map(one => try one.get() catch { case err: ExecutionException => throw err.getCause })

  // A request at the storage has these headers and those of Java's client, each once, and
  // nothing of the SDK's client.
  def bare(req: LinkFar.Req, names: String*): Unit = {
    // Before Java 19 its client states the length of a GET, which is 0.
    val stated = if ("GET" == req.method && Runtime.version().feature() < 19) Set("content-length") else Set.empty[String]
    expect(Nil, req.names.filterNot(PLATFORM ++ names ++ stated), "what it adds")
    expect(req.names.distinct, req.names)
    sure(!(req.url + req.headers).contains(CorpusWire.CANARY), req.url + req.headers)
  }
}
