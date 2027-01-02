// What the suites of a file that goes by a link share.

import java.net.URI
import java.util.{LinkedHashMap, Locale, Map => JMap}

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{Config, ProjectNameSDK, SdkEntity}

// How a slot's link is come by is its kind: an action hands one out at each call, a load
// answers the record that states one, and what a create or an update answered is the only
// record that will. `complete` is the operation that ends a write, as the model states it.
final class LinkSlot(val at: SdkBinaryTestMain.Slot, val way: String, val kind: String,
    val complete: JMap[String, Object], val rank: Int) {

  def entity: String = at.entity
  def slot: String = at.slot
  def op: String = at.op
  def point: JMap[String, Object] = at.point

  override def toString: String = entity + "." + op + (if (slot.isEmpty) "" else ":" + slot)
}

object LinkSupport {

  import CorpusCase.{list, mapOf, member, sub}
  import SdkBinaryTestMain.{entityPoints, rawBinary, slotName}
  import SdkTestSupport.{jl, om}

  private val WRITES = Seq("create", "update", "patch")

  // The slots, as the generator makes them: each link a point states, by its slot
  // and direction, an action's first, then a plain load's, then a plain create's.
  // One that opens an upload session of `sessions` comes after any to the file.
  def linkSlots(sessions: Set[String]): Seq[LinkSlot] =
    sub(Config.sharedConfig(), "entity").keySet.asScala.toSeq.sorted.flatMap { entity =>
      val found = for {
        op <- Seq("load", "list", "create", "update", "patch", "remove")
        point <- entityPoints(entity, op)
        plain = slotName(point).isEmpty
        link <- list(point.get("links")).map(mapOf)
        session = link.get("session")
        if session == null || ("write" == link.get("dir") && sessions(String.valueOf(session)))
      } yield new LinkSlot(new SdkBinaryTestMain.Slot(entity, String.valueOf(link.get("slot")), op, point),
        String.valueOf(link.get("dir")), if (!plain) "action" else if ("load" == op) "load" else "record",
        link.get("complete") match { case one: JMap[_, _] => mapOf(one); case _ => null },
        (if (!plain) 0 else if ("load" == op) 1 else if ("create" == op) 2 else 3) + (if (session == null) 0 else 4))
      found.sortBy(_.rank).distinctBy(one => (one.slot, one.way))
    }

  // Whether a link can take a file of the slot in place of the slot's own operation.
  def linked(at: SdkBinaryTestMain.Slot): Boolean =
    Seq("load", "list", "create", "update", "patch", "remove").flatMap(entityPoints(at.entity, _))
      .flatMap(point => list(point.get("links"))).exists(link =>
        "write" == member(link, "dir") && at.slot == member(link, "slot"))

  // The operations that move the slot's bytes themselves.
  def directOps(ref: LinkSlot): Seq[String] = {
    val reads = "read" == ref.way
    (if (reads) Seq("load") else WRITES).filter(op => entityPoints(ref.entity, op).exists(point =>
      rawBinary(point.get(if (reads) "response" else "body")) && ref.slot == slotName(point)))
  }

  // Runs with the slot's links stated as `facts`, in place of the model's.
  def stating[T](ref: LinkSlot, facts: Seq[Object])(run: => T): T = {
    val entity = sub(sub(Config.sharedConfig(), "entity"), ref.entity)
    val links = ref.point.get("links")
    val paths = entity.get("links")
    ref.point.put("links", jl(facts*))
    entity.put("links", jl((list(paths) ++ facts.map(member(_, "url")))*))
    try run
    finally {
      if (links == null) ref.point.remove("links") else ref.point.put("links", links)
      if (paths == null) entity.remove("links") else entity.put("links", paths)
    }
  }

  // What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
  // `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
  // hands its link out, and `#ENDOP` for that of the one that completes a write.
  def wordsOf(ref: LinkSlot, origin: JMap[String, Object]): Map[String, String] =
    origin.asScala.toSeq.flatMap { case (name, url) =>
      val word = name.toUpperCase(Locale.ROOT)
      Seq(word -> String.valueOf(url), word + "HOST" -> URI.create(String.valueOf(url)).getHost)
    }.toMap ++ Map(
      "SLOTOP" -> key(ref, if ("read" == ref.way) "load" else if (WRITES.contains(ref.op)) ref.op else "update", ref.slot),
      "LINKOP" -> key(ref, ref.op, slotName(ref.point)),
      "ENDOP" -> key(ref, member(ref.complete, "op"), member(ref.complete, "action")))

  private def key(ref: LinkSlot, op: Object, action: Object): String =
    ref.entity + "." + op + (if (action == null || "" == action) "" else ":" + action)

  // The slot's handle, by its link alone but where an operation moves as many bytes as
  // `direct` itself, or any number where that is none. An SDK whose model has no slot
  // ships no handle, so the classes of it are found beside that of one the entity makes.
  def handle(client: ProjectNameSDK, ent: SdkEntity, ref: LinkSlot, ways: Seq[Object], session: Object,
      direct: Object): Object = {
    val made = SdkBinaryTestMain.binaryOf(ent, ref.slot)
    val link = create(made, "BinaryLinkDef", ref.op, slotName(ref.point), if (session == null) null else jl(session))
    val op = if (direct == null) null else directOps(ref).head
    val most = direct match { case n: java.lang.Number => n.longValue; case _ => -1L }
    val reads = "read" == ref.way
    val slot = create(made, "BinarySlotDef", ref.slot, if (reads) op else null, if (reads) null else op,
      java.lang.Long.valueOf(most), om(ways.map(way => String.valueOf(way) -> link)*))
    val entctx = client.getUtility().makeContext(om("entity" -> ent), client.getRootCtx())
    create(made, "BinaryHandle", ent, entctx, om(ref.slot -> slot), ref.slot)
  }

  private def create(made: Object, kind: String, args: Object*): Object =
    Class.forName(made.getClass.getPackageName + "." + kind).getConstructors
      .find(args.length == _.getParameterCount).get.newInstance(args*).asInstanceOf[Object]
}
