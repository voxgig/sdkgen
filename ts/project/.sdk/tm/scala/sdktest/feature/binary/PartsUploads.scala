// The uploads in numbered parts that this SDK has, and what a case's requests hold by
// its model.

import java.util.{LinkedHashMap, Locale, Map => JMap}

import scala.jdk.CollectionConverters.*
import scala.util.matching.Regex

import SCALAPACKAGE.core.Config

final class PartsKey(val name: String, val field: String)

abstract class PartsUploads(kase0: JMap[String, Object], val entity: String) extends CorpusSupport(kase0) {

  import CorpusCase.{count, list, member, sub}
  import PartsUploads.*
  import SdkTestSupport.{jl, om}

  // What opens the upload, and how many the API has opened.
  val opening: JMap[String, Object] = openingOf(entity, kase)
  var uploads = 0

  // The API's record of each by its key, and of the one that the entity stands for.
  val records = new LinkedHashMap[String, JMap[String, Object]]()
  var record: JMap[String, Object] = null

  // What a completion is to list of each part that the API was sent.
  var entries = Vector.empty[Object]

  // How many parts were asked for, and the link of the last.
  var asked = 0
  var url = ""

  // What the upload's entity held before a send, and what it is to hold, or answer, after it.
  var before: Object = null
  var made: JMap[String, Object] = null

  override def open: Boolean = bodyHashed() && "form" == kindOf(entity).get("bytes")

  // What the braces stand for in the nth part, or in the whole file after the last.
  def valuesOf(n: Int): JMap[String, Object] = {
    val file = sub(kase, "file")
    val parts = list(file.get("parts")).map(count)
    val (from, size) = if (n < parts.size) (parts.take(n).sum, parts(n)) else (0L, count(file.get("size")))
    val out = om("number" -> java.lang.Long.valueOf(first(entity) + n), "offset" -> java.lang.Long.valueOf(from),
      "size" -> java.lang.Long.valueOf(size),
      "range" -> ("bytes " + from + "-" + (from + size - 1) + "/" + file.get("size")))
    sub(file, "hash").forEach((name, of) => out.put(name, member(of, String.valueOf(n))))
    out
  }

  // What a request is to give its endpoint, by the model's names.
  def argsOf(role: String, n: Int): JMap[String, Object] = {
    val op = sub(factsOf(entity), role)
    val values = valuesOf(n)
    val out = new LinkedHashMap[String, Object]()
    val names = if ("open" == role) opening.keySet.asScala.toSeq
      else if (op.get("args") != null) list(op.get("args")).map(String.valueOf) else argumentsFor(entity, role)
    names.foreach(name => out.put(name, opening.get(name)))
    for ((name, text) <- sub(op, "fields").asScala) {
      val value = valueOf(String.valueOf(text), values, record)
      if (value != null) out.put(name, if (list(op.get("text")).contains(name)) String.valueOf(value) else value)
    }
    if (op.get("entity") == null && "open" != role) out.put(keyOf(entity).name, member(record, keyOf(entity).field))
    if ("complete" == role && op.get("list") != null) {
      out.put(String.valueOf(op.get("list")), jl(entries.take(list(member(kase.get("file"), "parts")).size)*))
    }
    out.values.removeIf(_ == null)
    out
  }
}

object PartsUploads {

  import CorpusCase.{ORIGIN, changed, count, list, mapOf, member, merged, sub, text}
  import SdkBinaryTestMain.{entityPoints, params, slotName}
  import SdkTestSupport.{B, jl, om}

  private val ROLES = Seq("part", "complete", "abort", "held")

  private val BRACES = "\\{([\\w:]+)\\}".r

  private val LONE = "^\\{(\\w+)\\}$".r

  private val HASHED = "\\{(md5|sha\\d+)".r

  // Whether the API's own signature holds a hash of the body, which a form has none of.
  def bodyHashed(): Boolean = {
    val signer = sub(list(Config.sharedConfig().get("schemes")).headOption.orNull, "hmac")
    Seq("sign", "value").exists(one => text(signer.get(one)).contains("bodyhash"))
  }

  def modelOf(entity: String): JMap[String, Object] = sub(sub(Config.sharedConfig(), "entity"), entity)

  def factsOf(entity: String): JMap[String, Object] = sub(modelOf(entity), "session")

  def textsOf(item: Object): Seq[String] = item match {
    case one: String => Seq(one)
    case _ => mapOf(item).values.asScala.toSeq.map(String.valueOf)
  }

  private def partSize(kase: JMap[String, Object]): Object = {
    val file = sub(kase, "file")
    if (file.get("part") != null) file.get("part") else list(file.get("parts")).head
  }

  private def argumentsOf(point: JMap[String, Object]): Seq[String] =
    Seq("params", "query", "header", "cookie").flatMap(kind => list(sub(point, "args").get(kind)))
      .map(arg => String.valueOf(member(arg, "name")))

  // The names of what a load is to be given, which the model's facts leave out.
  def argumentsFor(entity: String, role: String): Seq[String] =
    if ("load" != role) Nil else pointsOf(entity, om("op" -> role)).flatMap(argumentsOf)

  def keyOf(entity: String): PartsKey = {
    val id = sub(modelOf(entity), "id")
    val name = String.valueOf(id.getOrDefault("name", "id"))
    new PartsKey(name, String.valueOf(id.getOrDefault("field", name)))
  }

  private def operations(entity: String): Seq[JMap[String, Object]] =
    ROLES.map(sub(factsOf(entity), _)).filter(!_.isEmpty)

  def pointsOf(own: String, op: JMap[String, Object]): Seq[JMap[String, Object]] =
    entityPoints(String.valueOf(op.getOrDefault("entity", own)), String.valueOf(op.get("op")))
      .filter(slotName(_) == op.getOrDefault("action", ""))

  def kindOf(entity: String): JMap[String, Object] = {
    val facts = factsOf(entity)
    val part = sub(facts, "part")
    val complete = sub(facts, "complete")
    val bytes = sub(part, "bytes").get("kind")
    val stated = Seq(part.get("fields"), complete.get("item"), complete.get("fields")).flatMap(textsOf).mkString(",")
    om("bytes" -> bytes, "reads" -> B("load" == part.get("op")),
      "loads" -> B(java.lang.Boolean.TRUE == facts.get("loads")),
      "apart" -> B(part.get("entity") != null || !Seq("create", "load").contains(part.get("op"))),
      "complete" -> B(!complete.isEmpty), "made" -> B(complete.get("entity") != null),
      "list" -> B(complete.get("list") != null), "held" -> B(facts.get("held") != null),
      "abort" -> B(facts.get("abort") != null), "ranged" -> B(stated.contains("{range}")),
      "plugins" -> jl((if (HASHED.findFirstIn(stated).isEmpty) Nil else Seq("digest")) ++
        (if ("link" == bytes) Seq("indirect") else Nil)*))
  }

  // What the words of a case stand for, beside a signature.
  def wordOf(entity: String, word: String, n: Int): String = {
    val facts = factsOf(entity)
    val part = sub(facts, "part")
    val complete = sub(facts, "complete")
    val said: Object = word match {
      case "API" | "FAR" => ORIGIN.get(word.toLowerCase(Locale.ROOT))
      case "NO" => String.valueOf(first(entity) + n)
      case "MADE" => complete.getOrDefault("entity", entity)
      case "PARTOP" => opKey(entity, part)
      case "WRITEOP" => opKey(entity, if ("load" == part.get("op")) merged(part, om("op" -> "update")) else part)
      case "ENDOP" => opKey(entity, if (complete.isEmpty) om("op" -> "create") else complete)
      case "OPENOP" => opKey(entity, om("op" -> "create"))
      case "LOADOP" => opKey(entity, om("op" -> "load"))
      case "GIVEUP" => sub(facts, "abort").get("op")
      case "GIVEACT" => sub(facts, "abort").getOrDefault("action", "")
      case "KEY" => keyOf(entity).name
      case "FIELD" => keyOf(entity).field
      case _ => null
    }
    if (said == null) null else String.valueOf(said)
  }

  private def opKey(entity: String, op: JMap[String, Object]): String =
    String.valueOf(op.getOrDefault("entity", entity)) + "." + op.get("op") +
      (if (op.get("action") == null) "" else ":" + op.get("action"))

  def first(entity: String): Long = sub(factsOf(entity), "part").get("first") match {
    case null => 1L
    case n => count(n)
  }

  // What opens an upload: what its endpoint needs, the size of its parts where the API
  // says that, and what of this body another operation requires as well.
  def openingOf(entity: String, kase: JMap[String, Object]): JMap[String, Object] = {
    val ops = operations(entity)
    val declared = ops.flatMap(pointsOf(entity, _)).flatMap(argumentsOf)
    val opening = params(pointsOf(entity, om("op" -> "create")).head)
    for (name <- ops.flatMap(op => list(op.get("args"))).map(String.valueOf) if !declared.contains(name)) {
      opening.put(name, name + "-1")
    }
    sized(entity, kase, opening)
    opening
  }

  private def sized(entity: String, kase: JMap[String, Object], record: JMap[String, Object]): Unit =
    sub(factsOf(entity), "size").get("part") match {
      case path: String => SdkTestSupport.place(record, path, partSize(kase), true)
      case _ =>
    }

  def recordOf(entity: String, kase: JMap[String, Object], id: Object, stated: Object): JMap[String, Object] = {
    val record = new LinkedHashMap[String, Object]()
    for (path <- operations(entity).flatMap(op => textsOf(op.get("fields"))) if !path.contains("{")) {
      SdkTestSupport.place(record, path, String.valueOf(id) + "-" + path.replaceAll("\\W", "-"), true)
    }
    sized(entity, kase, record)
    merged(record, om(keyOf(entity).field -> id), stated)
  }

  // What a text of the model stands for: a value alone in braces keeps its type, and a
  // text without braces is a path.
  def valueOf(text: String, values: JMap[String, Object], from: Object): Object =
    if (!text.contains("{")) text.split("\\.", -1).foldLeft(from)(member)
    else {
      val value = text match {
        case LONE(name) => values.get(name)
        case _ => BRACES.replaceAllIn(text, found =>
          Regex.quoteReplacement(String.valueOf(values.getOrDefault(found.group(1), "#ANY"))))
      }
      if (value == null || String.valueOf(value).contains("#ANY")) "#ANY" else value
    }

  // Runs with the facts of a case. An operation takes each value whose name begins with `x-`,
  // which only a case gives it, in a header, and there each of the case's own arguments too.
  def stating[T](entity: String, kase: JMap[String, Object])(run: => T): T = {
    val session = factsOf(entity)
    val key = keyOf(entity)
    val field = kase.getOrDefault("key", key.field)
    val facts = merged(om("slot" -> om("action" -> "whole")), changed(session, kase.getOrDefault("session", om())))
    facts.put("size", if (kase.containsKey("size")) kase.get("size")
      else if (sub(session, "size").get("part").isInstanceOf[String]) session.get("size")
      else om("part" -> partSize(kase)))
    if (sub(kase, "session").containsKey("slot")) facts.remove("slot")
    val was = scala.collection.mutable.ArrayBuffer[(JMap[String, Object], String, Option[Object])]()
    def state(at: JMap[String, Object], name: String, value: Object): Unit = {
      was += ((at, name, if (at.containsKey(name)) Some(at.get(name)) else None))
      at.put(name, value)
    }
    for (role <- Seq("open", "load") ++ ROLES) {
      val op = sub(facts, role)
      val fields = sub(op, "fields")
      val added = om(sub(kase, "args").asScala.toSeq.map { case (name, of) => name -> member(of, role) }
        .filter(_._2 != null)*)
      val headers = merged(om(fields.keySet.asScala.toSeq.filter(_.startsWith("x-")).map(_ -> B(false))*), added)
      // The model names the key of the record, which a case can spell otherwise.
      if (!op.isEmpty) {
        facts.put(role, merged(op, om(
          "fields" -> om(fields.asScala.toSeq.map { case (name, of) => name -> (if (key.field == of) field else of) }*),
          "args" -> jl((list(op.get("args")) ++ added.keySet.asScala)*))))
      }
      for (point <- pointsOf(entity, if (op.isEmpty) om("op" -> (if ("open" == role) "create" else role)) else op)) {
        val args = sub(point, "args")
        state(point, "args", merged(args, om("header" -> jl((list(args.get("header")) ++
          headers.asScala.toSeq.map { case (name, reqd) =>
            om("name" -> name, "orig" -> name, "type" -> "`$STRING`", "kind" -> "header", "reqd" -> reqd)
          })*))))
      }
    }
    state(modelOf(entity), "session", facts)
    state(modelOf(entity), "id", om("name" -> key.name, "field" -> field))
    try run
    finally was.reverseIterator.foreach {
      case (at, name, Some(value)) => at.put(name, value)
      case (at, name, None) => at.remove(name)
    }
  }

  def uploadsFor(kase: JMap[String, Object]): Seq[String] =
    sub(Config.sharedConfig(), "entity").keySet.asScala.toSeq.sorted
      .filter(entity => "parts" == factsOf(entity).get("dialect")).filter { entity =>
        val kind = kindOf(entity)
        list(kind.get("plugins")).forall(one => SdkBinaryTestMain.has(String.valueOf(one))) &&
          sub(kase, "upload").asScala.forall { case (name, want) =>
            if (list(want).isEmpty) kind.get(name) == want else list(want).contains(kind.get(name))
          }
      }
}
