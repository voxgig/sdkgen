package KOTLINPACKAGE.sdktest

// The shared cases of a file that an entity sends in numbered parts. Each runs on every
// upload of this SDK that it is for, with what it states in place of the model's facts.

import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.BinaryDelegate.SessionEntity
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.feature.TestFeature
import KOTLINPACKAGE.sdktest.CorpusCase.ORIGIN
import KOTLINPACKAGE.sdktest.CorpusCase.UNSAID
import KOTLINPACKAGE.sdktest.CorpusCase.bytesOf
import KOTLINPACKAGE.sdktest.CorpusCase.changed
import KOTLINPACKAGE.sdktest.CorpusCase.count
import KOTLINPACKAGE.sdktest.CorpusCase.differs
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.same
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusCase.text

@Suppress("UNCHECKED_CAST")
private class PartsWorld(kase: Map<String, Any?>, entity: String) : PartsApi(kase, entity) {

  private fun made(): SdkEntity = ACCESSOR[this.entity]!!.invoke(this.client, *arrayOf<Any?>(null)) as SdkEntity

  // A new client's entity stands for the upload that there is.
  override fun begin() {
    this.ent = made()
    this.record?.let { this.ent.data(merged(this.opening, it)) }
  }

  // In test mode a mock holds records of each entity that an upload's file can go to.
  override fun mocked(options: Map<String, Any?>): Map<String, Any?> {
    val out = merged(options)
    val names = if (true == out.remove("empty")) listOf()
      else listOf(this.complete, suite.sub(this.facts, "slot")).mapNotNull { it["entity"]?.toString() }
    out["entity"] = names.associateWithTo(linkedMapOf<String, Any?>()) {
      linkedMapOf("p1" to linkedMapOf<String, Any?>(), "p2" to linkedMapOf<String, Any?>())
    }
    return out
  }

  private fun named(names: List<Any?>): Map<String, Any?> = this.opening.filterKeys { it in names }

  private fun run(op: String, args: Map<String, Any?>, ctrl: MutableMap<String, Any?>): Any? =
    suite.call(this.ent, op, arrayOf(MutableMap::class.java, MutableMap::class.java), args, ctrl)

  override fun call(step: Map<String, Any?>, ctrl: MutableMap<String, Any?>): Any? {
    val key = keyOf(this.entity).name
    this.before = null
    if ("open" == step["do"]) {
      this.record = null
      run("create", changed(this.opening, step["give"] ?: mapOf<String, Any?>()) as Map<String, Any?>, ctrl)
      val record = this.record ?: this.ent.data() as Map<String, Any?>
      this.record = record
      this.records[record[this.field].toString()] = record
      return null
    }
    // A step can name another upload, by what it loads or by its match.
    merged(step["give"], step["match"])[key]?.let { other ->
      this.record = merged(this.records[other.toString()], mapOf(this.field to other))
    }
    when (step["do"]) {
      "load" -> run("load", merged(named(argumentsFor(this.entity, "load")),
        mapOf(key to this.record!![this.field]), step["give"]), ctrl)
      "give up" -> {
        val abort = suite.sub(this.facts, "abort")
        run(abort["op"].toString(),
          merged(named(list(abort["args"])), abort["action"]?.let { mapOf("\$action" to it) }), ctrl)
      }
      "abort" -> this.client.binary.abort(this.last, ctrl)
      else -> return send(step, ctrl)
    }
    return null
  }

  private fun send(step: Map<String, Any?>, ctrl: MutableMap<String, Any?>): Any? {
    step["token"]?.let { this.ent = (made() as SessionEntity).resume(changed(this.last, it)) }
    step["match"]?.let { this.ent.match(merged(this.opening, this.ent.match(), it)) }
    step["data"]?.let { this.ent.data(changed(this.ent.data(), it)) }
    step["parts"]?.let { (this.kase["file"] as MutableMap<String, Any?>)["parts"] = it }
    expect(list(step["wire"]).flatMap { legs(it as Map<String, Any?>) })
    val held = this.ent.data()
    val source = suite.sub(step, "source")
    var bytes: Any? = bytesOf(this.kase, mapOf("from" to 0, "size" to member(this.kase["file"], "size")) + source)
    if (source["name"] != null) {
      bytes = this.client.binary.bytes(bytes, mapOf("name" to source["name"], "type" to source["type"]))
    }
    val opts = step["opts"] as? Map<String, Any?>
    // The entity's own method names the class of what completes the file, which a case can
    // take away.
    val entctx = this.client.getUtility().makeContext(linkedMapOf("entity" to this.ent), this.client.getRootCtx())
    val answer = if (this.complete.isEmpty())
      this.client.binaryFeature!!.sessionSend(this.ent, entctx, mapOf("dialect" to "parts"), bytes, opts, ctrl)
      else (this.ent as SessionEntity).send(bytes, opts, ctrl)
    this.before = held
    return answer
  }

  // A link is asked for each part before its bytes go, and nothing completes an upload that
  // its last part ends.
  private fun legs(one: Map<String, Any?>): List<Map<String, Any?>> {
    val req = suite.sub(one, "req")
    val op = req["op"]
    val linked = "link" == member(this.part["bytes"], "kind")
    val leg = one + ("req" to mapOf("op" to "leg", "part" to req["part"],
      "headers" to mapOf("content-type" to "#ANY")))
    return when {
      "complete" == op && this.complete.isEmpty() -> listOf()
      "leg" == op -> listOf(leg)
      linked && "part" == op -> listOf(mapOf("req" to req + ("op" to "ask")), leg)
      else -> listOf(one + ("req" to req + ("op" to (if (linked || "ask" != op) op else "part"))))
    }
  }

  override fun token(): Map<String, Any?>? = (this.ent as SessionEntity).token()

  // What send() leaves: the token, the entity that it answers, and in test mode the file.
  override fun outcome(out: Map<String, Any?>, got: Any?, token: Map<String, Any?>?): List<String> {
    val wrong = differs(token, out.getOrDefault("token", UNSAID), "the token").toMutableList()
    if (member(out["token"], "offset") != null && this.entries.isNotEmpty()) {
      val empty = 0L == count(member(this.kase["file"], "size"))
      val went = parts().indices.count { empty || count(valuesOf(it)["offset"]) < count(token!!["offset"]) }
      same(wrong, "what the token lists", token!!["parts"],
        if (this.complete["list"] == null || 0 == went) null else this.entries.take(went))
    }
    if (this.before != null) answer(wrong, got as SdkEntity, out["made"])
    if (out.containsKey("slot")) {
      val slot = suite.sub(this.facts, "slot")
      val want = merged(out["slot"])
      val of = (slot["entity"] ?: this.entity).toString()
      val id = want.remove("id") ?: if (of == this.entity) member(this.ent.data(), this.field) else "p1"
      val test = this.client.features.first { "test" == it.name } as TestFeature
      val file = suite.sub(suite.sub(test.slots(), of), id.toString())[slot["action"].toString()]
      same(wrong, "the file in the slot", file != null, out["slot"] != null)
      wrong.addAll(differs(file, want, "the file in the slot"))
    }
    return wrong
  }

  private fun answer(wrong: MutableList<String>, got: SdkEntity, named: Any?) {
    val other = this.complete["entity"]?.toString()
    val file = got.data() as Map<String, Any?>
    // The entity keeps its record where nothing that it sends answers one.
    val own = if (this.complete.isEmpty() && this.part["entity"] != null) this.before
      else this.records[file[this.field].toString()]
    if (other == null) {
      same(wrong, "what send() answers", got === this.ent, true)
    } else {
      same(wrong, "the entity that send() answers", got.name, other)
      same(wrong, "the record of the upload", this.ent.data(), this.before)
    }
    if (named != null) {
      same(wrong, "the record of the file", file[keyOf(other ?: this.entity).field], named)
    } else {
      same(wrong, "the record of the file", file, this.made ?: if (other == null) own else file)
    }
  }

  private fun same(wrong: MutableList<String>, what: String, value: Any?, want: Any?) {
    if (!same(value, want)) wrong.add("$what is " + text(value) + ", not " + text(want))
  }
}

@Suppress("UNCHECKED_CAST")
class PartsCorpusTest {

  private fun missing(kase: Map<String, Any?>): String? = CorpusSupport.lacksOf(kase, listOf("session-parts"))
    ?: if (PartsUploads.uploadsFor(kase).isEmpty()) "an upload like " + text(suite.sub(kase, "upload")) else null

  private fun runCase(raw: Map<String, Any?>): List<String> {
    val found = mutableListOf<String>()
    for (entity in PartsUploads.uploadsFor(raw)) {
      PartsUploads.stating(entity, raw) {
        val kase = CorpusCase.filledIn(raw, System.currentTimeMillis()) { word, n ->
          PartsUploads.wordOf(entity, word, n)
        } as MutableMap<String, Any?>
        kase["origin"] = ORIGIN
        PartsWorld(kase, entity).runSteps().forEach { found.add("$it ($entity)") }
      }
    }
    return found
  }

  @Test
  fun sharedCases() = CorpusSupport.runSection("parts", ::missing, ::runCase)
}
