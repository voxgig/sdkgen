// What a shared case of the binary feature writes as data, and how what is sent
// differs from it.

import java.lang.reflect.Modifier
import java.nio.charset.StandardCharsets
import java.time.{Instant, ZoneOffset}
import java.time.format.DateTimeFormatter
import java.util.{Collections, IdentityHashMap, LinkedHashMap, Locale, List => JList, Map => JMap, Set => JSet}

import scala.jdk.CollectionConverters.*
import scala.util.matching.Regex

import SCALAPACKAGE.core.{Context, Helpers, ProjectNameSDK, SdkClient, SdkError, Utility}
import SCALAPACKAGE.utility.struct.Struct

object CorpusCase {

  import SdkTestSupport.{I, jl, om}

  // A request as the transport of a case has it.
  final class Got(val url: String, val method: String, val headers: JMap[String, Object], val body: Array[Byte])

  private val BLOCK = Array.tabulate[Byte](65536)(i => (i * 7 + (i >> 8)).toByte)

  private val WORD = "#([A-Z]+)(\\d?)".r

  private val RESPONSE = "^`(body.*)`$".r

  private val OWNERS = Set[Class[?]](classOf[Class[?]], classOf[SdkClient], classOf[ProjectNameSDK],
    classOf[Context], classOf[Utility])

  val ORIGIN: JMap[String, Object] = om("api" -> "https://api.example.test",
    "far" -> "https://files.example.test", "other" -> "https://other.example.test")

  // What stands for a value that a case says nothing of.
  val UNSAID = new Object()

  def mapOf(node: Object): JMap[String, Object] = Helpers.toMapAny(node) match {
    case null => JMap.of()
    case held => held
  }

  def merged(maps: Object*): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    maps.foreach(one => out.putAll(mapOf(one)))
    out
  }

  def sub(node: Object, key: String): JMap[String, Object] = mapOf(mapOf(node).get(key))

  def list(node: Object): Seq[Object] = node match {
    case l: JList[_] => l.toArray.toSeq
    case _ => Nil
  }

  def count(said: Object): Long = said match {
    case n: java.lang.Number => n.longValue
    case _ => 0L
  }

  // Each link's own signature, a secret by its length.
  def signature(n: Int): String = "Zq8tLmW2xYb4Rk0c" + n

  private def timeAs(form: String, at: Long): Object = {
    def text(pattern: String, ms: Long): String =
      DateTimeFormatter.ofPattern(pattern, Locale.US).withZone(ZoneOffset.UTC).format(Instant.ofEpochMilli(ms))
    form match {
      case "iso" => text("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'", at)
      case "seconds" => java.lang.Long.valueOf(at / 1000)
      case "millis" => java.lang.Long.valueOf(at)
      case "local" => text("uuuu-MM-dd'T'HH:mm:ss", at)
      case "offset" => text("uuuu-MM-dd'T'HH:mm:ss'+02:00'", at + 7200000)
      case "http" => text("EEE, dd MMM uuuu HH:mm:ss 'GMT'", at)
    }
  }

  // A case with each word replaced, as `#SIG1` by the signature of the first link, and
  // `{ in: 60 }` by a time so many seconds from `now`.
  def filledIn(node: Object, now: Long, wordOf: (String, Int) => String): Object = node match {
    case text: String => WORD.replaceAllIn(text, found => {
      val n = found.group(2).toIntOption.getOrElse(0)
      val said = if ("SIG" == found.group(1)) signature(n) else wordOf(found.group(1), n)
      Regex.quoteReplacement(if (said == null) found.matched else said)
    })
    case l: JList[_] => jl(list(l).map(filledIn(_, now, wordOf))*)
    case m: JMap[_, _] => mapOf(m).get("in") match {
      case seconds: java.lang.Number =>
        timeAs(String.valueOf(mapOf(m).getOrDefault("as", "iso")), now + Math.round(1000 * seconds.doubleValue))
      case _ => om(mapOf(m).asScala.toSeq.map { case (name, one) =>
        String.valueOf(filledIn(name, now, wordOf)) -> filledIn(one, now, wordOf)
      }*)
    }
    case other => other
  }

  // Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
  // `from` where and how many, else to the file's end.
  def bytesOf(kase: JMap[String, Object], body: Object): Array[Byte] = Helpers.toMapAny(body) match {
    case null => (if (body == null) "" else String.valueOf(body)).getBytes(StandardCharsets.UTF_8)
    case said if said.containsKey("json") =>
      (" " * count(said.get("pad")).toInt + text(said.get("json"))).getBytes(StandardCharsets.UTF_8)
    case said =>
      val from = count(said.get("from"))
      val size = if (said.get("size") != null) count(said.get("size")) else count(member(kase.get("file"), "size")) - from
      Array.tabulate[Byte](Math.max(0L, size).toInt)(i => BLOCK((from.toInt + i) % BLOCK.length))
  }

  // A map with what a case states in place of its members, deep within it, where null
  // takes one out.
  def changed(held: Object, stated: Object): Object = Helpers.toMapAny(stated) match {
    case null => stated
    case members =>
      val out = merged(held)
      for ((name, value) <- members.asScala) {
        val made = changed(out.get(name), value)
        if (made == null) out.remove(name) else out.put(name, made)
      }
      out
  }

  // What a map, a list or the record of a feature has by this name.
  def member(node: Object, name: String): Object = node match {
    case null => null
    case m: JMap[_, _] => mapOf(m).get(name)
    case l: JList[_] => name.toIntOption.flatMap(list(l).lift).orNull
    case other => fields(other).get(name)
  }

  // What an object of this SDK shows of itself, less the client that it belongs to.
  private def fields(node: Object): JMap[String, Object] = {
    def held(kind: Class[?]): Seq[String] = if (kind == null) Nil else
      kind.getDeclaredFields.toSeq.filter(one => !Modifier.isStatic(one.getModifiers) && !OWNERS(one.getType))
        .map(_.getName) ++ held(kind.getSuperclass)
    val names = held(node.getClass).toSet
    om(node.getClass.getMethods.toSeq.filter(one => 0 == one.getParameterCount && names(one.getName)).map { one =>
      one.setAccessible(true)
      one.getName -> (try one.invoke(node) catch { case _: ReflectiveOperationException => null })
    }*)
  }

  // A value as data: of an object of this SDK its public fields.
  private def plain(node: Object, within: JSet[Object]): Object = node match {
    case null | _: java.lang.Number | _: java.lang.Boolean => node
    case raw: Array[Byte] => new String(raw, StandardCharsets.ISO_8859_1)
    case other =>
      val own = other.getClass.getName.startsWith("SCALAPACKAGE.")
      if (!own && !other.isInstanceOf[JMap[?, ?]] && !other.isInstanceOf[JList[?]]) return String.valueOf(other)
      if (!within.add(other)) return null
      val out: Object = other match {
        case l: JList[_] => jl(list(l).map(plain(_, within))*)
        case m => om((if (own) fields(m) else mapOf(m)).asScala.toSeq.map { case (name, one) =>
          String.valueOf(name) -> plain(one, within)
        }*)
      }
      within.remove(other)
      out
  }

  def text(node: Object): String =
    Struct.jsonify(plain(node, Collections.newSetFromMap(new IdentityHashMap[Object, java.lang.Boolean]())), om("indent" -> I(0)))

  def quoted(err: Throwable): String = err.getMessage + "\n" + err.getStackTrace.mkString("\n") + (err match {
    case told: SdkError => text(told.toMap())
    case _ => ""
  }) + (if (err.getCause == null) "" else "\n" + quoted(err.getCause))

  // Whether two values are the same as data, whatever the kind of their numbers.
  def same(got: Object, want: Object): Boolean = (got, want) match {
    case (a: java.lang.Number, b: java.lang.Number) =>
      0 == new java.math.BigDecimal(a.toString).compareTo(new java.math.BigDecimal(b.toString))
    case (a: JMap[_, _], b: JMap[_, _]) =>
      mapOf(a).keySet == mapOf(b).keySet && mapOf(a).asScala.forall { case (name, one) => same(one, mapOf(b).get(name)) }
    case (a: JList[_], b: JList[_]) => list(a).corresponds(list(b))(same)
    case _ => got == want
  }

  // How a value differs from what a case says of it, if anything: a map names only
  // what the case is about, null is nothing, and `#ANY` is anything else.
  def differs(got: Object, want: Object, at: String): Seq[String] = want match {
    case _ if want eq UNSAID => Nil
    case m: JMap[_, _] => mapOf(m).asScala.toSeq.flatMap { case (name, one) => differs(member(got, name), one, at + "." + name) }
    case l: JList[_] => list(l).zipWithIndex.flatMap { case (one, i) => differs(member(got, String.valueOf(i)), one, at + "." + i) }
    case _ if (if ("#ANY" == want) got != null else same(got, want)) => Nil
    case _ => Seq(at + " is " + text(got) + ", not " + text(want))
  }

  // The words that a text does not have in their order, and those it is to lack.
  def misses(text: String, has: Object, lacks: Object, at: String): Seq[String] = {
    var from = 0
    list(has).map(String.valueOf).filter { word =>
      val found = text.indexOf(word, from)
      if (0 <= found) from = found + word.length
      found < 0
    }.map(at + " lacks " + _) ++ list(lacks).map(String.valueOf).filter(text.contains).map(at + " has " + _)
  }

  // The answer of an endpoint that has this for its record, where the model takes it from.
  def recorded(point: JMap[String, Object], record: Object, headers: Object): JMap[String, Object] = {
    val json = new LinkedHashMap[String, Object]()
    val path = RESPONSE.findFirstMatchIn(String.valueOf(sub(point, "transform").get("res"))).map(_.group(1)).getOrElse("body")
    SdkTestSupport.place(json, path, record, true)
    om("headers" -> merged(om("content-type" -> "application/json"), headers), "body" -> om("json" -> json.get("body")))
  }
}
