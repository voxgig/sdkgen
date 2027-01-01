package KOTLINPACKAGE.sdktest

// The shared cases of a file that goes by a link which an answer hands out, and of
// one sent in an upload session at such a link: calls on a slot's handle.

import java.net.URI

import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.TestFactory

import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.sdktest.CorpusCase.Got
import KOTLINPACKAGE.sdktest.CorpusCase.UNSAID
import KOTLINPACKAGE.sdktest.CorpusCase.bytesOf
import KOTLINPACKAGE.sdktest.CorpusCase.changed
import KOTLINPACKAGE.sdktest.CorpusCase.differs
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.signature
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusCase.text

internal val SESSION_PLUGIN = mapOf("graph" to "session-graph", "google" to "session-google",
  "ietf" to "session-rufh", "tus" to "session-tus")

private val SLOTS by lazy { LinkSupport.linkSlots(SESSION_PLUGIN.keys) }

private val PLAIN: Array<Class<*>> = arrayOf(Map::class.java, Map::class.java)

// A case runs on a slot of this SDK, with what the model is to say of its links.
@Suppress("UNCHECKED_CAST")
private class LinkWorld(kase: Map<String, Any?>, private val ref: LinkSlot, private val facts: List<Any?>) :
  CorpusSupport(kase) {

  private val api = member(kase["origin"], "api").toString() + "/"
  private var handle: Any? = null

  // How many links the API gave, and the URL of the last.
  private var links = 0
  private var url = ""

  // The point that a request calls: of the link, of a completion, or of the slot's own
  // operation.
  private fun pointOf(which: Any?): Map<String, Any?> {
    if (which == null || "link" == which) return this.ref.point
    val complete = "complete" == which
    val action = if (complete) this.ref.complete!!["action"] ?: "" else this.ref.slot
    val op = if (complete) this.ref.complete!!["op"].toString() else LinkSupport.directOps(this.ref)[0]
    return suite.points(this.ref.entity, op).first { action == suite.slotName(it) }
  }

  // What the API answers with a record: the case's own, and in it each part of a
  // link where the model says that it stands, as the operation's answer holds it.
  override fun reply(req: Map<String, Any?>, res: Map<String, Any?>, got: Got): Map<String, Any?> {
    if (res["link"] == null && res["record"] == null) return res
    val point = pointOf(req["op"])
    val record = merged(suite.params(point), mapOf("id" to "p1"), res["record"])
    val headers = linkedMapOf<String, Any?>()
    if (res["link"] != null) {
      this.links++
      val fact = this.facts[0]
      val parts = merged(mapOf("url" to member(this.kase["origin"], "far").toString() +
        "/files/take?sig=" + signature(this.links)), res["link"])
      this.url = resolved(got.url, parts["url"])
      for ((name, value) in parts) put(record, headers, member(fact, name), value)
      for (path in suite.sub(member(fact, "complete"), "fields").values) put(record, headers, path, parts["part"])
    }
    val listed = "list" == this.ref.op && point === this.ref.point
    return merged(mapOf("status" to res["status"]),
      CorpusCase.recorded(point, if (listed) mutableListOf(record) else record, headers))
  }

  // By the platform, and not by the SDK's own rule, which the cases judge.
  private fun resolved(from: String, given: Any?): String = try {
    URI.create(from).resolve(given.toString()).toString()
  } catch (err: IllegalArgumentException) {
    ""
  }

  private fun put(record: MutableMap<String, Any?>, headers: MutableMap<String, Any?>, path: Any?, value: Any?) {
    if (path !is String || value == null) return
    if (path.startsWith("header:")) headers[path.substring(7)] = value
    else RunnerSupport.place(record, path, value, true)
  }

  override fun check(want: Map<String, Any?>, got: Got): Boolean {
    var method = want["method"]
    if ("api" == want["to"] && want["url"] == null && "file" != want["op"]) {
      val point = pointOf(want["op"])
      val parts = list(point["parts"]).map { it.toString() }
      val path = got.url.substringBefore('?').removePrefix(this.api).split("/")
      if (!got.url.startsWith(this.api) || path.size != parts.size ||
        parts.indices.any { !parts[it].startsWith("{") && parts[it] != path[it] }) {
        note("wire", listOf("it goes to ${got.url}, not to $parts"))
      }
      method = method ?: point["method"]
    } else {
      note("wire", differs(got.url, want["url"] ?: this.url, "its url"))
    }
    note("wire", differs(got.method, method ?: UNSAID, "its method"))
    val bare = want["bare"] as? Boolean ?: ("api" != want["to"])
    val body = if (want.containsKey("body")) want["body"] else if (bare) "" else "#ANY"
    if ("#ANY" != body && !got.body.contentEquals(bytesOf(this.kase, body))) {
      note("wire", listOf("its body of " + got.body.size + " byte(s) is not " + text(body)))
    }
    return bare
  }

  // In test mode a mock holds a record of the slot's entity, and a file in the slot.
  override fun mocked(options: Map<String, Any?>): Map<String, Any?> {
    val out = merged(options, mapOf("binary" to linkedMapOf<String, Any?>()))
    val file = out.remove("file")
    RunnerSupport.place(out, "entity." + this.ref.entity + ".p1",
      merged(suite.params(this.ref.point), out.remove("record")))
    if (file != null) {
      (out["binary"] as MutableMap<String, Any?>)[this.ref.entity] = linkedMapOf("p1" to linkedMapOf(
        this.ref.slot.ifEmpty { "\$body" } to
          linkedMapOf("type" to member(file, "type"), "data" to bytesOf(this.kase, member(file, "body")))))
    }
    return out
  }

  // The entity is one that names its record: that of a token, where there is one.
  override fun begin() {
    this.handle = null
    this.ent = this.ref.at.accessor.invoke(this.client, *arrayOf<Any?>(null)) as SdkEntity
    val last = this.last
    if (last != null) {
      this.ent.match(last["match"] as Map<String, Any?>)
    } else if ("record" != this.ref.kind) {
      this.ent.data(suite.arguer.held(this.ref.at))
      this.ent.match(suite.arguer.held(this.ref.at))
    }
  }

  // The handle that a step calls: a link of the caller's own, by default the last, or the
  // slot by its link alone, but where the case is about one that an operation writes as well.
  private fun handleOf(step: Map<String, Any?>): Any {
    if (step["own"] != null) {
      val opts = merged(mapOf("url" to this.url), step["own"])
      this.url = opts.remove("url").toString()
      return this.client.binary.link(this.url, opts)
    }
    val of = suite.sub(this.kase, "slot")
    return LinkSupport.handle(this.client, this.ent, this.ref, this.facts.map { member(it, "dir") },
      of["session"], of["direct"])
  }

  override fun call(step: Map<String, Any?>, ctrl: MutableMap<String, Any?>): Any? {
    val opts = step["opts"] as? Map<String, Any?>
    // The last token, or else the last link's URL.
    val token = changed(merged(mapOf("url" to this.url), this.last), step["token"] ?: mapOf<String, Any?>())
    if ("abort" == step["do"]) {
      this.client.binary.abort(token, ctrl)
      return null
    }
    if ("call" == step["do"]) {
      val args = LinkedHashMap(suite.params(this.ref.point))
      suite.slotName(this.ref.point).ifEmpty { null }?.let { args["\$action"] = it }
      val got = suite.call(this.ent, this.ref.op, arrayOf(MutableMap::class.java, MutableMap::class.java), args, ctrl)
      this.ent = (if (got is List<*>) got[0] else got) as SdkEntity
      return null
    }
    val handle = handleOf(step).also { this.handle = it }
    if ("bytes" == step["do"]) return suite.call(handle, "bytes", PLAIN, opts, ctrl)
    if ("link" == step["do"]) {
      val link = suite.call(handle, "link", arrayOf(String::class.java, *PLAIN), this.ref.way, opts, ctrl)
      this.url = link?.let { member(it, "url").toString() } ?: this.url
      return link
    }
    val source = step["source"]
    var given: Any? = source as? String ?: bytesOf(this.kase, source ?: mapOf<String, Any?>())
    (source as? Map<*, *>)?.get("type")?.let { given = this.client.binary.bytes(given, mapOf("type" to it)) }
    return suite.call(handle, "put", arrayOf(Any::class.java, *PLAIN), given,
      if (step.containsKey("token")) merged(opts, mapOf("resume" to token)) else opts, ctrl)
  }

  private fun told(what: String): Map<String, Any?>? =
    this.handle?.let { suite.call(it, what, arrayOf()) as Map<String, Any?>? }

  override fun token(): Map<String, Any?>? = told("token")

  override fun outcome(out: Map<String, Any?>, got: Any?, token: Map<String, Any?>?): List<String> {
    val wrong = mapOf("link" to got, "token" to token, "info" to told("info"), "record" to this.ent.data())
      .flatMap { (name, value) -> differs(value, out.getOrDefault(name, UNSAID), name) }
    val read = got as? ByteArray ?: ByteArray(0)
    if (!out.containsKey("bytes") || read.contentEquals(bytesOf(this.kase, out["bytes"]))) return wrong
    return wrong + ("the " + read.size + " byte(s) read are not " + text(out["bytes"]))
  }
}

@Suppress("UNCHECKED_CAST")
class LinkCorpusTest {

  // The slot that a case runs on: the first of its kind, by default of one whose link can
  // be asked for again, which no operation moves the bytes of. `apart` says whether its
  // own operation has another key than the one that hands out its link.
  private fun slotOf(want: Map<String, Any?>): LinkSlot? = SLOTS.firstOrNull { ref ->
    val words = LinkSupport.wordsOf(ref, mapOf())
    ref.way == want["way"] && (if (want["kind"] == null) "record" != ref.kind else want["kind"] == ref.kind) &&
      (want["method"] == null || want["method"] == ref.point["method"]) &&
      (want["direct"] != null) == LinkSupport.directOps(ref).isNotEmpty() &&
      (true != want["complete"] || ref.complete != null) &&
      // A link's form takes the encoder that only an SDK with such a body has.
      (true != want["form"] || suite.utility().codec["multipart"] != null) &&
      (want["apart"] == null || want["apart"] == (words["SLOTOP"] != words["LINKOP"]))
  }

  private fun missing(kase: Map<String, Any?>): String? {
    val want = suite.sub(kase, "slot")
    return CorpusSupport.lacksOf(kase, listOfNotNull("indirect", SESSION_PLUGIN[want["session"]]))
      ?: if (slotOf(want) == null) "a slot like " + text(want) else null
  }

  private fun runCase(raw: Map<String, Any?>): List<String> {
    val want = suite.sub(raw, "slot")
    val ref = slotOf(want)!!
    val origin = merged(CorpusCase.ORIGIN, raw["origin"])
    val words = LinkSupport.wordsOf(ref, origin)
    val now = 1000 * (1 + System.currentTimeMillis() / 1000)
    val kase = CorpusCase.filledIn(raw, now) { word, _ -> words[word] } as MutableMap<String, Any?>
    kase["origin"] = origin
    val facts = (kase["fact"] as? List<Any?> ?: listOf(kase["fact"])).map { fact ->
      val made = linkedMapOf<String, Any?>("url" to "link.href", "slot" to ref.slot, "dir" to ref.way)
      want["session"]?.let { made["session"] = it }
      if (true == want["complete"]) made["complete"] = ref.complete
      merged(made, fact)
    }
    return LinkSupport.stating(ref, facts) { LinkWorld(kase, ref, facts).runSteps() }
  }

  @TestFactory
  fun sections(): List<DynamicTest> = listOf("link", "session").map { name ->
    DynamicTest.dynamicTest(name) { CorpusSupport.runSection(name, ::missing, ::runCase) }
  }
}
