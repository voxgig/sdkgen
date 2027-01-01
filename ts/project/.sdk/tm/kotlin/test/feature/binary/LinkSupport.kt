package KOTLINPACKAGE.sdktest

// What the suites of a file that goes by a link share.

import java.net.URI

import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.suite

/**
 * How a slot's link is come by is its kind: an action hands one out at each
 * call, a load answers the record that states one, and what a create or an
 * update answered is the only record that will. `complete` is the operation
 * that ends a write, as the model states it.
 */
internal class LinkSlot(val at: BinaryTest.Slot, val way: String, val kind: String,
  val complete: Map<String, Any?>?, val rank: Int) {

  val entity get() = this.at.entity
  val slot get() = this.at.slot
  val op get() = this.at.op
  val point get() = this.at.point

  override fun toString(): String = "$entity.$op" + (if (slot.isEmpty()) "" else ":$slot")
}

@Suppress("UNCHECKED_CAST")
internal object LinkSupport {

  private val WRITES = listOf("create", "update", "patch")

  // The slots, as the generator makes them: each link a point states, by its slot
  // and direction, an action's first, then a plain load's, then a plain create's.
  // One that opens an upload session of `sessions` comes after any to the file.
  fun linkSlots(sessions: Collection<String>): List<LinkSlot> {
    val out = mutableListOf<LinkSlot>()
    for ((entity, accessor) in suite.accessors()) {
      val found = mutableListOf<LinkSlot>()
      for (op in listOf("load", "list", "create", "update", "patch", "remove")) {
        for (point in suite.points(entity, op)) {
          val plain = suite.slotName(point).isEmpty()
          val kind = if (!plain) "action" else if ("load" == op) "load" else "record"
          val rank = if (!plain) 0 else if ("load" == op) 1 else if ("create" == op) 2 else 3
          for (link in list(point["links"]).map { it as Map<String, Any?> }) {
            val session = link["session"]
            if (session == null || ("write" == link["dir"] && session in sessions)) {
              found.add(LinkSlot(BinaryTest.Slot(entity, accessor, link["slot"].toString(), op, point),
                link["dir"].toString(), kind, link["complete"] as? Map<String, Any?>,
                rank + (if (session == null) 0 else 4)))
            }
          }
        }
      }
      for (one in found.sortedBy { it.rank }) {
        if (out.none { it.entity == one.entity && it.slot == one.slot && it.way == one.way }) out.add(one)
      }
    }
    return out
  }

  // Whether a link can take a file of the slot in place of the slot's own operation.
  fun linked(at: BinaryTest.Slot): Boolean =
    listOf("load", "list", "create", "update", "patch", "remove").flatMap { suite.points(at.entity, it) }
      .flatMap { list(it["links"]) }.any { "write" == member(it, "dir") && at.slot == member(it, "slot") }

  // The operations that move the slot's bytes themselves.
  fun directOps(ref: LinkSlot): List<String> {
    val reads = "read" == ref.way
    return (if (reads) listOf("load") else WRITES).filter { op ->
      suite.points(ref.entity, op).any {
        suite.rawBinary(suite.sub(it, if (reads) "response" else "body")) && ref.slot == suite.slotName(it)
      }
    }
  }

  // Runs with the slot's links stated as `facts`, in place of the model's.
  fun <T> stating(ref: LinkSlot, facts: List<Any?>, run: () -> T): T {
    val entity = suite.sub(suite.config(), "entity")[ref.entity] as MutableMap<String, Any?>
    val point = ref.point as MutableMap<String, Any?>
    val links = point["links"]
    val paths = entity["links"]
    point["links"] = facts
    entity["links"] = list(paths) + facts.map { member(it, "url") }
    try {
      return run()
    } finally {
      point["links"] = links
      entity["links"] = paths
    }
  }

  // What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
  // `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
  // hands its link out, and `#ENDOP` for that of the one that completes a write.
  fun wordsOf(ref: LinkSlot, origin: Map<String, Any?>): Map<String, String> {
    val words = linkedMapOf<String, String>()
    for ((name, url) in origin) {
      words[name.uppercase()] = url.toString()
      words[name.uppercase() + "HOST"] = URI.create(url.toString()).host
    }
    words["SLOTOP"] = key(ref, if ("read" == ref.way) "load" else if (ref.op in WRITES) ref.op else "update", ref.slot)
    words["LINKOP"] = key(ref, ref.op, suite.slotName(ref.point))
    words["ENDOP"] = key(ref, ref.complete?.get("op"), ref.complete?.get("action"))
    return words
  }

  private fun key(ref: LinkSlot, op: Any?, action: Any?): String =
    ref.entity + "." + op + (if (action == null || "" == action) "" else ":$action")

  // The slot's handle, by its link alone but where an operation moves as many bytes as
  // `direct` itself, or any number where that is none. An SDK whose model has no slot
  // ships no handle, so the classes of it are those of one that the entity makes.
  fun handle(client: ProjectNameSDK, ent: SdkEntity, ref: LinkSlot, ways: List<Any?>, session: Any?,
    direct: Any?): Any {
    val made = if (ref.slot.isEmpty()) suite.call(ent, "binary", arrayOf())!!
    else suite.call(ent, "binary", arrayOf(String::class.java), ref.slot)!!
    val link = create(made, "LinkDef", ref.op, suite.slotName(ref.point), session?.let { listOf(it) })
    val op = if (direct == null) null else directOps(ref)[0]
    val reads = "read" == ref.way
    val def = create(made, "SlotDef", ref.slot, if (reads) op else null, if (reads) null else op,
      (direct as? Number)?.toLong(), ways.associate { it.toString() to link })
    val entctx = client.getUtility().makeContext(linkedMapOf("entity" to ent), client.getRootCtx())
    return create(made, "BinaryHandle", ent, entctx, mapOf(ref.slot to def), ref.slot)
  }

  private fun create(made: Any, type: String, vararg args: Any?): Any =
    Class.forName(made.javaClass.declaringClass.name + "$" + type).constructors
      .first { args.size == it.parameterCount }.newInstance(*args)
}
