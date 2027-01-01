package KOTLINPACKAGE.sdktest

// One upload of this SDK, by its model and what a case states in its place, with the far
// ends that take its file and the clients that send it.

import java.util.concurrent.CompletableFuture

import org.junit.jupiter.api.Assertions.assertEquals

import KOTLINPACKAGE.core.BinaryDelegate.SessionEntity
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.sdktest.CorpusCase.count
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusSupport.Companion.featured
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.ACCESSOR
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.argumentsFor
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.bodyHashed
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.factsOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.inside
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.keyOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.kindOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.modelOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.openingOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.pointsOf

private val PLAIN: Array<Class<*>> = arrayOf(Map::class.java, Map::class.java)

/** An entity that stands for an upload, or for what else a case calls by hand. */
@Suppress("UNCHECKED_CAST")
internal class Up(val ent: SdkEntity) {

  private val session: SessionEntity get() = this.ent as SessionEntity

  fun send(source: Any?, ctrl: Map<String, Any?>? = null, opts: Map<String, Any?>? = null): Any? =
    this.session.send(source, opts, ctrl)

  fun run(op: String, args: Map<String, Any?>): Any? = suite.call(this.ent, op, PLAIN, merged(args), null)

  fun token(): Map<String, Any?> = this.session.token()

  fun resume(token: Any?): Up = Up(this.session.resume(token) as SdkEntity)

  fun data(): Map<String, Any?> = this.ent.data() as Map<String, Any?>

  fun match(): Map<String, Any?> = this.ent.match() as Map<String, Any?>
}

@Suppress("UNCHECKED_CAST")
internal class PartsSite private constructor(val entity: String, kase: Map<String, Any?>) : FarSite() {

  val part = count(member(kase["file"], "part"))
  val opening = openingOf(entity, kase)
  val parts = PartsFar(this)

  @Volatile var size = count(member(kase["file"], "size"))

  // What each part's record has beside its own, and an upload's in the answer to a kind.
  @Volatile var more: Map<String, Any?> = mapOf()
  @Volatile var tells: Map<String, Any?> = mapOf()

  override fun hand(req: LinkFar.Req) = this.parts.hand(req)

  override fun keep(req: LinkFar.Req) = this.parts.store(req)

  fun facts(): Map<String, Any?> = factsOf(this.entity)

  fun kind(): Map<String, Any?> = kindOf(this.entity)

  fun does(kind: String): Boolean = true == kind()[kind]

  // Runs with other facts of the upload than those that the case began with.
  fun restated(change: (MutableMap<String, Any?>) -> Unit, run: () -> Unit) {
    val model = modelOf(this.entity) as MutableMap<String, Any?>
    val held = model.put("session", merged(facts()).also(change))
    try {
      run()
    } finally {
      model["session"] = held
    }
  }

  // Runs where a load of the upload itself hands out the link of each part, and the record
  // that opened the upload states one.
  fun handingOut(run: () -> Unit) {
    val own = suite.sub(facts(), "part")
    val links = pointsOf(this.entity, own)[0]["links"]
    val told = linkedMapOf<String, Any?>()
    PartsApi.linked(this.entity, told, links, this.far.far + "/parts/none")
    this.tells = mapOf("open" to told)
    val itself = mapOf("entity" to null, "accessor" to null, "args" to list(own["args"]) + keyOf(this.entity).name)
    val args = suite.sub(own, "fields").mapValues { mapOf("load" to false) }
    val points = pointsOf(this.entity, mapOf("op" to "load")).map { it as MutableMap<String, Any?> }
    val held = points.map { it.put("links", links) }
    try {
      // The completion then lists each answer whole, but for its link.
      PartsUploads.stating(this.entity, mapOf("file" to mapOf("part" to this.part), "args" to args,
        "session" to mapOf("part" to itself, "complete" to mapOf("item" to null))), run)
    } finally {
      for ((point, was) in points.zip(held)) if (was == null) point.remove("links") else point["links"] = was
    }
  }

  // The usual answers from here on, and nothing has come yet. What the API has stays.
  fun plan(): PartsSite {
    this.far.plan()
    this.parts.plan()
    this.signal = CompletableFuture()
    return this
  }

  // What the ends do with the nth request of a kind in place of the usual.
  fun rule(role: String, nth: Int, own: Own): PartsSite {
    this.parts.rule(role, nth, own)
    return this
  }

  // From here on these requests of a kind are refused.
  fun refusing(status: Int, role: String, vararg nths: Int): PartsSite {
    plan()
    for (nth in nths) rule(role, nth) { LinkFar.say(status) }
    return this
  }

  // A client with its credential, but where a signer would refuse the parts: a form has no
  // hash of its bytes, nor has a body that is read as it goes.
  fun client(binary: Map<String, Any?> = mapOf(), feature: Map<String, Any?> = mapOf(),
    options: Map<String, Any?> = mapOf()): ProjectNameSDK {
    val given = linkedMapOf<String, Any?>("base" to this.far.api, "path" to mapOf("prefix" to "", "suffix" to ""),
      "feature" to features(binary, feature))
    if (!authed() || bodyHashed() && ("form" == kind()["bytes"] || "limit" in options)) {
      given["auth"] = mapOf("active" to false)
    } else {
      given.putAll(RunnerSupport.credential(CorpusWire.KEY, CorpusWire.SECRET))
      RunnerSupport.place(given, "auth.active", true)
    }
    given.putAll(options)
    return ProjectNameSDK(RunnerSupport.filled(RunnerSupport.translated(given)))
  }

  // A project can start `retry`, so it is off where a case does not ask for it.
  private fun features(binary: Map<String, Any?>, feature: Map<String, Any?>): Map<String, Any?> =
    merged(if (featured("retry")) mapOf("retry" to mapOf("active" to false)) else null, feature,
      mapOf("binary" to merged(binary, mapOf("active" to true))))

  // The entities beside its own that the file goes to, or is completed into.
  private fun beside(): List<String> =
    listOf("complete", "slot").mapNotNull { suite.sub(facts(), it)["entity"]?.toString() }.distinct()

  // What names the record of each that an upload is for.
  fun naming(id: String): Map<String, Any?> = beside().associate { it + "_id" to id }

  // A client in test mode, with records for a file to go to.
  fun offline(binary: Map<String, Any?>, vararg ids: String): ProjectNameSDK {
    val held = beside().associateWith { name -> ids.associateWith { mapOf(keyOf(name).field to it) } }
    return ProjectNameSDK.testSDK(linkedMapOf("entity" to held),
      RunnerSupport.atPath(mapOf("feature" to features(binary, mapOf()))))
  }

  fun fresh(client: ProjectNameSDK): Up = fresh(client, this.entity)

  // An entity whose upload is open, with the requests before it forgotten.
  fun opened(client: ProjectNameSDK, more: Map<String, Any?> = mapOf()): Up {
    plan()
    val up = fresh(client)
    up.run("create", this.opening + more)
    plan()
    return up
  }

  // What a load of the upload takes beside its key.
  fun loadedBy(): Map<String, Any?> = this.opening.filterKeys { it in argumentsFor(this.entity, "load") }

  // Another entity that loads the last upload, by what the endpoint takes.
  fun loaded(client: ProjectNameSDK): Up {
    val up = fresh(client)
    up.run("load", loadedBy() + (keyOf(this.entity).name to this.parts.last().id))
    plan()
    return up
  }

  // Opens an upload of every other entity that has one, under this key.
  fun openOthers(client: ProjectNameSDK, key: Any?) {
    for (name in uploads() - this.entity) {
      fresh(client, name).run("create",
        openingOf(name, mapOf("file" to mapOf("part" to this.part))) + (keyOf(name).field to key))
    }
  }

  // What a call of an operation of the upload is given where a program makes it by hand.
  fun byHand(op: Map<String, Any?>, record: Map<String, Any?>): Map<String, Any?> {
    val out = merged(suite.params(pointsOf(this.entity, op)[0]), if (op["entity"] == null) record else null)
    for ((name, path) in suite.sub(op, "fields")) {
      if ("{" !in path.toString()) out[name] = inside(record, path.toString())
    }
    op["list"]?.let { out[it.toString()] = listOf<Any?>() }
    return out
  }

  fun roles(): List<String> = this.parts.requests().map { it.role }

  fun took(): List<LinkFar.Req> = this.far.took()

  // The requests of so many parts of an upload, and of its completion.
  fun flow(parts: Int): List<String> = List(parts) { "part" } + if (does("complete")) listOf("complete") else listOf()

  companion object {

    // Runs with what a case states in place of the facts of the model.
    fun on(entity: String, kase: Map<String, Any?>, run: (PartsSite) -> Unit) = PartsUploads.stating(entity, kase) {
      PartsSite(entity, kase).use { s ->
        run(s)
        assertEquals(listOf<String>(), s.far.wrong())
      }
    }

    // Each entity of this SDK that is an upload in parts.
    fun uploads(): List<String> = ACCESSOR.keys.filter { "parts" == factsOf(it)["dialect"] }.sorted()

    // The plugins that an upload needs and this SDK lacks.
    fun lacks(entity: String): List<String> =
      (list(kindOf(entity)["plugins"]).map { it.toString() } + "session-parts").filter { !suite.has(it) }

    fun fresh(client: ProjectNameSDK, entity: String): Up =
      Up(ACCESSOR.getValue(entity).invoke(client, *arrayOf<Any?>(null)) as SdkEntity)
  }
}
