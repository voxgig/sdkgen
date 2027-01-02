package KOTLINPACKAGE.sdktest

// What a case of a file that goes by a link has of its own: what the far ends answer, and
// the clients and handles that it makes.

import java.io.InputStream
import java.util.Collections
import java.util.concurrent.CompletableFuture
import java.util.concurrent.atomic.AtomicInteger

import org.junit.jupiter.api.Assertions.assertEquals

import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.signature
import KOTLINPACKAGE.sdktest.CorpusCase.suite

private val PART = Regex("bytes=(\\d+)-(\\d+)")

private val PLAIN: Array<Class<*>> = arrayOf(Map::class.java, Map::class.java)

private val GIVEN: Array<Class<*>> = arrayOf(Any::class.java, Map::class.java, Map::class.java)

/** An entity, and the handle of a slot or a link that moves its file. */
@Suppress("UNCHECKED_CAST")
internal class Moves(private val of: SdkEntity?, val handle: Any) {

  val ent: SdkEntity get() = this.of!!

  fun bytes(ctrl: Map<String, Any?>? = null): ByteArray = call("bytes", null, ctrl) as ByteArray

  fun stream(): InputStream = call("stream") as InputStream

  fun call(name: String, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): Any? =
    suite.call(this.handle, name, PLAIN, opts, ctrl)

  fun pipe(sink: Any): Any? = suite.call(this.handle, "pipe", GIVEN, sink, null, null)

  fun save(path: Any, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): Any? =
    suite.call(this.handle, "save", GIVEN, path, opts, ctrl)

  fun saveInto(dir: Any): Any? = suite.call(this.handle, "saveInto", GIVEN, dir, null, null)

  fun put(source: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): Any? =
    suite.call(this.handle, "put", GIVEN, source, opts, ctrl)

  fun link(way: String): Map<String, Any?> =
    suite.call(this.handle, "link", arrayOf(String::class.java, *PLAIN), way, null, null) as Map<String, Any?>

  fun info(): Map<String, Any?>? = suite.call(this.handle, "info", arrayOf()) as Map<String, Any?>?

  fun token(): Map<String, Any?>? = suite.call(this.handle, "token", arrayOf()) as Map<String, Any?>?
}

// With no slot there is the storage alone, and `url` is a link at it that no operation
// handed out.
@Suppress("UNCHECKED_CAST")
internal class LinkSite(private val of: LinkSlot?) : FarSite() {

  val ref: LinkSlot get() = this.of!!
  val url = this.far.far + "/files/take?sig=" + signature(1)

  // What each link states beside its URL, or in its place, with `#SIG` for its signature.
  var states: Map<String, Any?> = mapOf()

  // How many links were handed out before those of a plan.
  var before = 0

  // The storage's answers, where a case has its own kind of them.
  var store: Answer = ::gives
  private val links = AtomicInteger()

  override fun keep(req: LinkFar.Req) = this.store(req)

  fun fact(): Any? = list(this.ref.point["links"]).first { this.ref.slot == member(it, "slot") }

  // The usual answers from here on, and nothing has come yet.
  fun plan(): LinkSite {
    this.far.plan()
    this.signal = CompletableFuture()
    this.links.set(this.before)
    return this
  }

  // What the API does with its nth request of this plan, or with any for 0.
  fun api(nth: Int, answer: Answer): LinkSite {
    this.far.rule(false, nth, answer)
    return this
  }

  fun far(nth: Int, answer: Answer): LinkSite {
    this.far.rule(true, nth, answer)
    return this
  }

  fun asked(): List<LinkFar.Req> = this.far.asked()

  fun took(): List<LinkFar.Req> = this.far.took()

  // How many requests came to the API, and to the storage.
  fun counts(): List<Int> = listOf(asked().size, took().size)

  // The links that the storage was asked by, as the number in each one's signature.
  fun sigs(): String = took().joinToString(",") { it.url.substringAfter(CorpusWire.STEM) }

  // How often the API is asked for a link: never where the record has it already.
  fun asks(): Int = if ("record" == this.ref.kind) 0 else 1

  // The API's usual answer: that of the operation that ends a write, or of the one that
  // hands a link out, with each part of the link where the model says that it stands.
  override fun hand(req: LinkFar.Req) {
    val fact = fact()
    val end = suite.sub(fact, "complete")
    for (point in suite.points(this.ref.entity, end["op"].toString())) {
      if ((end["action"] ?: "") == suite.slotName(point) && req.method == point["method"] &&
        req.url.substringBefore('?') == path(point)) {
        return said(req, point, merged(mapOf("id" to "p1"), suite.params(point)), mapOf())
      }
    }
    val sig = signature(this.links.incrementAndGet())
    val record = merged(mapOf("id" to "p1"), suite.params(this.ref.point))
    val headers = linkedMapOf<String, Any?>()
    for ((name, value) in mapOf("url" to this.far.far + "/files/take?sig=#SIG") + this.states) {
      val at = member(fact, name) as? String ?: continue
      val given = (value as? String)?.replace("#SIG", sig) ?: value
      if (at.startsWith("header:")) headers[at.substring(7)] = given
      else RunnerSupport.place(record, at, given, true)
    }
    said(req, this.ref.point, if ("list" == this.ref.op) listOf(record) else record, headers)
  }

  private fun path(point: Map<String, Any?>): String =
    list(point["parts"]).joinToString("") { "/" + if (it.toString().startsWith("{")) "p1" else it }

  // The storage's usual answer: to a GET the file, or the part of it that is asked for.
  fun gives(req: LinkFar.Req) {
    if ("GET" != req.method) return req.reply(200, mapOf("etag" to LinkFar.ETAG), ByteArray(0))
    val media = if (this.of == null) null else member(fact(), "media")
    val headers = linkedMapOf<String, Any?>("etag" to LinkFar.ETAG, "content-type" to
      (media ?: "*/*").toString().replace("*/*", "application/octet-stream").replace("/*", "/x-take"),
      "content-disposition" to "attachment; filename=\"take.bin\"")
    val file = LinkFar.file()
    val part = PART.matchEntire(req.headers["range"] ?: "") ?: return req.reply(200, headers, file)
    val (from, to) = part.destructured
    headers["content-range"] = "bytes $from-$to/" + file.size
    req.reply(206, headers, file.copyOfRange(from.toInt(), to.toInt() + 1))
  }

  // A project can start `retry`, so it is off where a case does not ask for it.
  fun client(binary: Map<String, Any?> = mapOf(), feature: Map<String, Any?> = mapOf(),
    options: Map<String, Any?> = mapOf()): ProjectNameSDK {
    val retry = if (CorpusSupport.featured("retry")) mapOf("retry" to mapOf("active" to false)) else mapOf()
    return suite.harden.at(this.far.api, binary, merged(mapOf("path" to mapOf("prefix" to "", "suffix" to ""),
      "headers" to mapOf("x-canary" to CANARY, "cookie" to "sid=$CANARY")), options,
      mapOf("feature" to retry + feature)))
  }

  // A client in test mode, whose slot holds the file.
  fun offline(net: Map<String, Any?> = mapOf()): ProjectNameSDK {
    val given = linkedMapOf<String, Any?>("net" to net)
    if (this.of != null) {
      val media = member(fact(), "media")?.toString()
      val file = mapOf("data" to LinkFar.file(),
        "type" to if (media == null || "*" in media) "application/octet-stream" else media)
      given["entity"] = mapOf(this.ref.entity to
        mapOf("p1" to merged(mapOf("id" to "p1"), suite.params(this.ref.point))))
      given["binary"] = mapOf(this.ref.entity to mapOf("p1" to mapOf(this.ref.slot.ifEmpty { "\$body" } to file)))
    }
    return ProjectNameSDK.testSDK(given,
      RunnerSupport.atPath(mapOf("feature" to mapOf("binary" to mapOf("active" to true)))))
  }

  // What the mock holds in the slot.
  fun slot(client: ProjectNameSDK): Map<String, Any?> =
    suite.sub(member(member(mock(client).slots(), this.ref.entity), "p1"), this.ref.slot)

  // The same here, where the call that answers a record is no part of a case.
  fun on(client: ProjectNameSDK): Moves {
    var made: Moves? = null
    this.far.aside { made = moves(this.ref, client) }
    this.links.set(this.before)
    return made!!
  }

  // A file at this case's link, which no operation handed out.
  fun own(client: ProjectNameSDK, vararg opts: Pair<String, Any?>): Moves =
    Moves(null, client.binary.link(this.url, mapOf(*opts)))

  // The bodies of the storage's answers from now on, each of which knows whether it is let go.
  fun bodies(client: ProjectNameSDK): List<Let> {
    val out = Collections.synchronizedList(mutableListOf<Let>())
    wrapped(client) { fetch, ctx, url, def ->
      val answer = fetch(ctx, url, def) as Map<String, Any?>
      if (!url.startsWith(this.far.far)) answer
      else {
        val body = answer["body"]
        val let = Let((body as? InputStream)?.readAllBytes() ?: body?.toString()?.toByteArray() ?: ByteArray(0))
        out.add(let)
        merged(answer, mapOf("body" to let))
      }
    }
    return out
  }

  companion object {
    const val CANARY = CorpusWire.CANARY

    // Runs on a slot whose link states what the model says, or with `more` than its usual
    // places.
    fun on(ref: LinkSlot?, more: Map<String, Any?>? = null, run: (LinkSite) -> Unit) {
      val within = {
        LinkSite(ref).use { s ->
          run(s)
          assertEquals(listOf<String>(), s.far.wrong())
        }
      }
      if (ref == null) return within()
      val own = list(ref.point["links"]).filter { ref.slot == member(it, "slot") && ref.way == member(it, "dir") }
      LinkSupport.stating(ref, if (more == null) own else listOf(mapOf("url" to "link.href",
        "expires" to "link.until", "method" to "link.method", "headers" to "link.headers",
        "slot" to ref.slot, "dir" to ref.way) + more), within)
    }

    fun said(req: LinkFar.Req, point: Map<String, Any?>, record: Any?, headers: Map<String, Any?>) {
      val out = CorpusCase.recorded(point, record, headers)
      req.reply(200, suite.sub(out, "headers"), CorpusCase.text(member(out["body"], "json")).toByteArray())
    }

    private fun entity(ref: LinkSlot, client: ProjectNameSDK): SdkEntity =
      ref.at.accessor.invoke(client, *arrayOf<Any?>(null)) as SdkEntity

    // What a plain call of the operation that hands the link out answers, or the first of it.
    fun record(ref: LinkSlot, client: ProjectNameSDK): SdkEntity {
      val action = suite.slotName(ref.point)
      val got = suite.call(entity(ref, client), ref.op, PLAIN, merged(mapOf("id" to "p1"),
        suite.params(ref.point), if (action.isEmpty()) mapOf() else mapOf("\$action" to action)), null)
      return (if (got is List<*>) got[0] else got) as SdkEntity
    }

    // An entity that has what the slot's link comes from, and the slot's handle.
    fun moves(ref: LinkSlot, client: ProjectNameSDK): Moves {
      val ent = if ("record" == ref.kind) record(ref, client) else entity(ref, client).also {
        it.data(suite.arguer.held(ref.at))
        it.match(suite.arguer.held(ref.at))
      }
      return Moves(ent, (if (ref.slot.isEmpty()) suite.call(ent, "binary", arrayOf())
        else suite.call(ent, "binary", arrayOf(String::class.java), ref.slot))!!)
    }
  }
}
