// The API of a shared case of an upload in numbered parts: what it holds each request
// against, and what it answers where the case does not say it.

import java.net.{URLDecoder, URLEncoder}
import java.nio.charset.StandardCharsets
import java.time.Instant
import java.util.{LinkedHashMap, Locale, List => JList, Map => JMap}

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.utility.Json

abstract class PartsApi(kase0: JMap[String, Object], entity0: String) extends PartsUploads(kase0, entity0) {

  import CorpusCase.{Got, ORIGIN, bytesOf, changed, count, differs, list, mapOf, member, merged, recorded, same, signature,
    sub, text}
  import PartsApi.*
  import PartsUploads.*
  import SdkTestSupport.{jl, om}

  val facts: JMap[String, Object] = factsOf(entity)
  val part: JMap[String, Object] = sub(facts, "part")
  val complete: JMap[String, Object] = sub(facts, "complete")
  val field: String = keyOf(entity).field

  def parts(): Seq[Object] = list(member(kase.get("file"), "parts"))

  private def wrong(what: String): Unit = note("wire", Seq(what))

  private def isPart(bytes: Array[Byte], n: Int): Unit = {
    val of = valuesOf(n)
    if (!java.util.Arrays.equals(bytes, bytesOf(kase, om("from" -> of.get("offset"), "size" -> of.get("size"))))) {
      wrong("its " + bytes.length + " byte(s) are not part " + n)
    }
  }

  // The bytes of the file that a form has under a name.
  private def fileIn(body: Array[Byte], field: Object): Array[Byte] = {
    val form = new String(body, StandardCharsets.ISO_8859_1)
    val from = form.indexOf("\r\n\r\n", form.indexOf("; name=\"" + field + "\"")) + 4
    body.slice(from, form.indexOf("\r\n" + form.takeWhile(_ != '\r'), from))
  }

  def check(want: JMap[String, Object], got: Got): Boolean = {
    val op = String.valueOf(want.get("op"))
    val n = if (want.get("part") == null) parts().size else count(want.get("part")).toInt
    if ("leg" == op) {
      note("wire", differs(om("url" -> got.url, "method" -> got.method), om("url" -> url, "method" -> "PUT"), "it"))
      isPart(got.body, n)
      return true
    }
    val role = if ("ask" == op) "part" else op
    val args = argsOf(role, n)
    val point = pointOf(role, args)
    val names = list(point.get("parts")).map(String.valueOf)
    val path = names.map { one =>
      if (!one.startsWith("{")) one
      else URLEncoder.encode(String.valueOf(args.get(one.drop(1).dropRight(1))), StandardCharsets.UTF_8).replace("+", "%20")
    }.mkString("/")
    note("wire", differs(om("method" -> got.method, "url" -> got.url.takeWhile(_ != '?')),
      om("method" -> point.get("method"), "url" -> (String.valueOf(ORIGIN.get("api")) + "/" + path)), "it"))

    val bytes = sub(part, "bytes")
    if ("part" == op) isPart(if ("raw" == bytes.get("kind")) got.body else fileIn(got.body, bytes.get("field")), n)
    val json = String.valueOf(got.headers.get("content-type")).startsWith("application/json")
    val body = if (json) Json.parseOrNull(new String(got.body, StandardCharsets.UTF_8)) else null
    val query = searched(got.url.dropWhile(_ != '?').drop(1))
    for ((name, value) <- args.asScala if !names.contains("{" + name + "}")) {
      val asked = declared(point, "query", name)
      val header = declared(point, "header", name)
      val held: Object = if (asked != null) query.getOrElse(wireOf(asked, name), null)
        else if (header != null) got.headers.get(wireOf(header, name).toLowerCase(Locale.ROOT)) else member(body, name)
      val sent = if (asked == null && header == null) value else String.valueOf(value)
      if (if ("#ANY" == value) held == null else !same(held, sent)) {
        wrong("its " + name + " is " + text(held) + ", not " + text(value))
      }
    }
    false
  }

  // The endpoint that a request is for: the one that asks for the most of what it is given.
  private def pointOf(role: String, args: JMap[String, Object]): JMap[String, Object] = {
    val stated = sub(factsOf(entity), role)
    val op = if (stated.isEmpty) om("op" -> (if ("open" == role) "create" else role)) else stated
    pointsOf(entity, op).filter(asks(_).forall(name => args.get(name) != null)).maxByOption(asks(_).size).getOrElse(om())
  }

  private def tags(n: Int): JMap[String, Object] =
    om(textsOf(complete.get("item")).filter(_.startsWith("header:")).map(_.substring(7) -> ("\"tag-" + n + "\""))*)

  // What the API answers, where the case does not say it: a part with values for the
  // completion to list, which a link's bytes are answered with in part.
  def reply(req: JMap[String, Object], res: JMap[String, Object], got: Got): JMap[String, Object] = {
    if (res.get("record") == null && (res.get("status") != null || res.get("body") != null)) return res
    val op = String.valueOf(req.get("op"))
    if ("leg" == op) return om("headers" -> tags(asked))
    val role = if ("ask" == op) "part" else op
    val index = count(req.get("part")).toInt
    val point = pointOf(role, if ("open" == role) opening else argsOf(role, index))
    val headers = sub(res, "headers")
    role match {
      case "open" =>
        uploads += 1
        entries = Vector.empty
        made = null
        record = recordOf(entity, kase, "up-" + uploads, res.get("record"))
        recorded(point, record, headers)
      case "load" =>
        record = merged(opening, recordOf(entity, kase, record.get(field), res.get("record")))
        recorded(point, record, headers)
      case "complete" =>
        val other = complete.get("entity")
        val finished = if (other == null) merged(record, om("title" -> "finished"))
          else om(keyOf(String.valueOf(other)).field -> "made-1", "title" -> "finished")
        made = mapOf(changed(finished, res.getOrDefault("record", om())))
        merged(res, recorded(point, made, headers))
      case "held" =>
        recorded(point, if (res.get("record") != null) res.get("record") else jl(list(res.get("parts")).map(listed)*), headers)
      case "part" => answeredPart(req, point, index)
      case _ => recorded(point, record, headers)
    }
  }

  // The API lists its parts in records of its own, with their tags bare of quotes. It
  // gives the number of each only where the completion lists nothing.
  private def listed(n: Object): Object = {
    val index = count(n).toInt
    if (complete.get("list") == null) om("no" -> valuesOf(index).get("number"))
    else unquoted(entries(index) match {
      case one: JMap[_, _] => one
      case tag => om("tag" -> tag)
    })
  }

  private def answeredPart(req: JMap[String, Object], point: JMap[String, Object], index: Int): JMap[String, Object] = {
    asked += 1
    val n = asked
    val own = complete.isEmpty && part.get("entity") == null
    val answer = merged(if (own) record else om("id" -> ("part-" + n)), om("note" -> ("n" + n)))
    val item = complete.get("item")
    for (path <- textsOf(item) if !path.contains("{") && !path.contains(":") && "id" != path) {
      SdkTestSupport.place(answer, path, "value-" + n, true)
    }
    val headers = tags(n)
    val values = valuesOf(index)
    def at(path: Object): Object = {
      val told = String.valueOf(path)
      if (told.startsWith("header:")) headers.get(told.substring(7)) else valueOf(told, values, answer)
    }
    val entry: Object = item match {
      case null => merged(answer)
      case path: String => at(path)
      case _ => om(mapOf(item).asScala.toSeq.map { case (name, path) => name -> at(path) }*)
    }
    entries = entries.padTo(index + 1, null).updated(index, entry)
    if (own) made = answer
    if ("ask" == req.get("op")) {
      url = String.valueOf(ORIGIN.get("far")) + "/parts/" + n + "?sig=" + signature(n)
      linked(entity, answer, point.get("links"), url)
    }
    recorded(point, answer, headers)
  }
}

object PartsApi {

  import CorpusCase.{list, mapOf, member, sub}
  import PartsUploads.factsOf
  import SdkTestSupport.om

  def asks(point: JMap[String, Object]): Seq[String] = list(sub(point, "select").get("exist")).map(String.valueOf)

  private def declared(point: JMap[String, Object], kind: String, name: String): Object =
    list(sub(point, "args").get(kind)).find(name == member(_, "name")).orNull

  def wireOf(arg: Object, name: String): String = String.valueOf(mapOf(arg).getOrDefault("orig", name))

  def searched(query: String): Map[String, String] =
    query.split("&").toSeq.filter(_.nonEmpty).reverse.map { pair =>
      val said = pair.split("=", 2).map(URLDecoder.decode(_, StandardCharsets.UTF_8))
      said(0) -> said.lift(1).getOrElse("")
    }.toMap

  def unquoted(node: Object): Object = node match {
    case text: String => text.replace("\"", "")
    case m: JMap[_, _] => om(mapOf(m).asScala.toSeq.map { case (name, one) => name -> unquoted(one) }*)
    case other => other
  }

  // States a link for a part's bytes where the model says that a record has it.
  def linked(entity: String, record: JMap[String, Object], links: Object, url: String): Unit = {
    val slot = sub(sub(factsOf(entity), "part"), "bytes").get("slot")
    val link = mapOf(list(links).find(one => "write" == member(one, "dir") && slot == member(one, "slot")).orNull)
    SdkTestSupport.place(record, String.valueOf(link.get("url")), url, true)
    if (link.get("expires") != null) {
      SdkTestSupport.place(record, String.valueOf(link.get("expires")), Instant.now().plusSeconds(3600).toString, true)
    }
  }
}
