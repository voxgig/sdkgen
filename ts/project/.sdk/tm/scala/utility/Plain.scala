package SCALAPACKAGE.utility

import java.net.http.HttpHeaders
import java.time.{LocalDateTime, LocalTime, OffsetDateTime, OffsetTime, Year, ZoneId, ZonedDateTime}
import java.time.format.DateTimeFormatter.{ISO_LOCAL_DATE_TIME, ISO_LOCAL_TIME, ISO_OFFSET_DATE_TIME, ISO_OFFSET_TIME}
import java.time.temporal.{TemporalAccessor, TemporalAmount}
import java.util.{ArrayList, IdentityHashMap, LinkedHashMap, List => JList, Map => JMap}
import scala.concurrent.duration.FiniteDuration
import scala.jdk.CollectionConverters._

import SCALAPACKAGE.core.{BinarySource, Entity}
import SCALAPACKAGE.utility.struct.Struct

object Plain {

  /** A value as the one JSON has for it: a date as ISO 8601 text, an enum case
    * or a UUID as its text, an array, a collection or a tuple as a list, a case
    * class as a map of its members, an Option as its value. The same value where
    * nothing in it changes, and one JSON has no form for stays.
    */
  def plain(value: Any): Object = plainIn(value.asInstanceOf[Object], new IdentityHashMap())

  // The form of each value the walk has reached: itself, until its form is
  // known, so that one that holds itself ends the walk.
  private type Forms = IdentityHashMap[Object, Object]

  private def plainIn(value: Object, forms: Forms): Object = value match {
    case null | _: String | _: java.lang.Boolean | _: Array[Byte] | _: BinarySource => value
    case number: BigDecimal => number.bigDecimal
    case number: BigInt => number.bigInteger
    case _: java.lang.Number => value
    case _ =>
      if (!forms.containsKey(value)) {
        forms.put(value, value)
        val text = textOf(value)
        forms.put(value, if (text != null) text else plainParts(value, forms))
      }
      forms.get(value)
  }

  private def plainParts(value: Object, forms: Forms): Object = value match {
    case map: JMap[_, _] => plainMap(map.asInstanceOf[JMap[Object, Object]], forms)
    case map: scala.collection.Map[_, _] => plainMap(mapOf(map), forms)
    case list: JList[_] => plainList(list.asInstanceOf[JList[Object]], forms)
    case option: Option[_] => plainIn(option.getOrElse(null).asInstanceOf[Object], forms)
    case option: java.util.Optional[_] => plainIn(option.asInstanceOf[java.util.Optional[Object]].orElse(null), forms)
    case year: Year => java.lang.Integer.valueOf(year.getValue)
    case entity: Entity => plainIn(entity.data(), forms)
    case items: java.util.Collection[_] => plainList(listOf(items.asScala), forms)
    case items: IterableOnce[_] => plainList(listOf(items), forms)
    case tuple: Tuple => plainList(listOf(tuple.productIterator), forms)
    case _ if value.getClass.isArray =>
      plainList(listOf(Iterator.tabulate(java.lang.reflect.Array.getLength(value))(java.lang.reflect.Array.get(value, _))), forms)
    case named: Product if nameless(named) => named.toString
    case record: Product => plainMap(mapOf(record.productElementNames.zip(record.productIterator)), forms)
    case _ => value
  }

  // A case that holds nothing, of an enum or as an object, is its name.
  private def nameless(value: Product): Boolean = 0 == value.productArity &&
    (value.isInstanceOf[scala.reflect.Enum] || value.getClass.getName.endsWith("$"))

  private def listOf(items: IterableOnce[_]): JList[Object] = {
    val out = new ArrayList[Object]()
    items.iterator.foreach(item => out.add(item.asInstanceOf[Object]))
    out
  }

  private def mapOf(items: IterableOnce[(Any, Any)]): JMap[Object, Object] = {
    val out = new LinkedHashMap[Object, Object]()
    items.iterator.foreach { case (key, value) => out.put(key.asInstanceOf[Object], value.asInstanceOf[Object]) }
    out
  }

  private def plainMap(map: JMap[Object, Object], forms: Forms): Object = {
    val out = new LinkedHashMap[String, Object]()
    var same = true
    map.forEach((key, value) => {
      val item = plainIn(value, forms)
      same = same && key.isInstanceOf[String] && (item eq value)
      out.put(nameOf(key), item)
    })
    if (same) map else out
  }

  private def plainList(list: JList[Object], forms: Forms): Object = {
    val out = new ArrayList[Object](list.size)
    var same = true
    list.forEach(value => {
      val item = plainIn(value, forms)
      same = same && (item eq value)
      out.add(item)
    })
    if (same) list else out
  }

  private def nameOf(key: Any): String = String.valueOf(plain(key))

  // Null where the value has no text form of its own.
  private def textOf(value: Object): String = value match {
    case _: CharSequence | _: Character | _: java.lang.Enum[_] | _: Enumeration#Value | _: java.util.UUID |
        _: java.net.URI | _: java.net.URL | _: java.util.Currency => value.toString
    case symbol: Symbol => symbol.name
    case chars: Array[Char] => new String(chars)
    case length: FiniteDuration => java.time.Duration.ofNanos(length.toNanos).toString
    case _ => dateText(value)
  }

  // The toString of a time leaves out seconds that are zero, and that of a
  // zoned one adds the zone's name.
  private def dateText(value: Object): String = value match {
    case time: LocalTime => time.format(ISO_LOCAL_TIME)
    case time: LocalDateTime => time.format(ISO_LOCAL_DATE_TIME)
    case time: OffsetTime => time.format(ISO_OFFSET_TIME)
    case time: OffsetDateTime => time.format(ISO_OFFSET_DATE_TIME)
    case time: ZonedDateTime => time.format(ISO_OFFSET_DATE_TIME)
    case time: java.util.Calendar =>
      OffsetDateTime.ofInstant(time.toInstant, time.getTimeZone.toZoneId).format(ISO_OFFSET_DATE_TIME)
    case time: java.util.Date => instantText(time)
    case _: Year => null
    case _: TemporalAccessor | _: TemporalAmount | _: ZoneId => value.toString
    case _ => null
  }

  // java.sql's Date and Time have no instant, and an ISO text of their own.
  private def instantText(value: java.util.Date): String =
    try value.toInstant.toString
    catch { case _: UnsupportedOperationException => value.toString }

  /** Names with their values, from any map or a list of pairs. Null for anything else. */
  def nameMap(value: Any): JMap[String, Object] = value match {
    case headers: HttpHeaders =>
      val out = new LinkedHashMap[String, Object]()
      headers.map().forEach((name, values) => out.put(name, String.join(", ", values)))
      out
    case _ => plain(value) match {
      case map: JMap[_, _] => map.asInstanceOf[JMap[String, Object]]
      case list: JList[_] => pairMap(list.asScala.toList)
      case _ => null
    }
  }

  private def pairMap(list: List[Any]): JMap[String, Object] = {
    val pairs = list.collect {
      case pair: JList[_] if 2 == pair.size => nameOf(pair.get(0)) -> pair.get(1).asInstanceOf[Object]
    }
    if (pairs.size < list.size) return null
    val out = new LinkedHashMap[String, Object]()
    for (name <- pairs.map(_._1).distinct) {
      val values = pairs.collect { case (`name`, value) => value }
      out.put(name, if (1 == values.size) values.head else listOf(values))
    }
    out
  }

  /** The names and values of a call's own headers, each value as the text that
    * goes out. A null stays, since it drops the client's header of its name.
    */
  def headerMap(value: Any): JMap[String, Object] = {
    val held = nameMap(value)
    if (held == null) return null
    val out = new LinkedHashMap[String, Object]()
    held.forEach((name, item) => out.put(name, if (item == null) null else headerText(name, item)))
    out
  }

  def headerText(name: String, value: Object): String =
    MakeUrl.simpleItems(value).map(wireText)
      .mkString(if ("cookie".equalsIgnoreCase(name)) "; " else ",")

  /** The text that goes out. Struct's own takes a number through a double. */
  def wireText(value: Object): String = value match {
    case n: java.lang.Number if 1e15 <= math.abs(n.doubleValue) && math.abs(n.doubleValue) <= Double.MaxValue =>
      Struct.jsonify(n)
    case _ => Struct.stringify(value)
  }

  /** A raw request's arguments as the pipeline reads them: its headers, query and
    * params as maps, and its path and method as text. The path takes a query
    * passed as text. An IllegalArgumentException names an argument that is none
    * of these.
    */
  def directArgs(passed: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    if (passed != null) out.putAll(passed)
    val path = textual(out.get("path")) match { case null => ""; case text => text.toString }
    textual(out.get("query")) match {
      case query: String =>
        out.put("path", withQuery(path, query.stripPrefix("?").stripPrefix("&")))
        out.remove("query")
      case _ => out.put("path", path)
    }
    if (out.get("method") != null) out.put("method", textual(out.get("method")).toString)

    for (name <- Seq("headers", "query", "params") if out.get(name) != null) {
      val held = nameMap(out.get(name))
      if (held == null) {
        throw new IllegalArgumentException("raw request: \"" + name + "\" takes names with their values, got " +
          out.get(name).getClass.getTypeName)
      }
      out.put(name, held)
    }
    out
  }

  private def textual(value: Object): Object =
    if (value == null) null
    else textOf(value) match { case null => value; case text => text }

  private def withQuery(path: String, text: String): String = {
    if (text.isEmpty) return path
    val (route, query, fragment) = MakeUrl.partUrl(path)
    val join = if (query.isEmpty) "?" else if (query.endsWith("?") || query.endsWith("&")) "" else "&"
    route + query + join + text + fragment
  }

  /** Whether a plain value is of one of JSON's own types. */
  def hasForm(value: Object): Boolean = value match {
    case null | _: String | _: java.lang.Number | _: java.lang.Boolean | _: JMap[_, _] | _: JList[_] => true
    case _ => false
  }

  def formless(value: Object, at: String = "", loop: Boolean = false): String =
    "request body: the value" + (if (at.isEmpty) "" else " of \"" + at + "\"") + " has no JSON form (" +
      (if (loop) "a circular reference" else value.getClass.getTypeName) + ")"

  /** A plain body's JSON text. An IllegalArgumentException names the first value JSON has no form for. */
  def jsonBody(value: Object): String = {
    refuseFormless(value, "", Nil)
    Struct.jsonify(value, java.util.Map.of("indent", 0))
  }

  private def refuseFormless(value: Object, at: String, above: List[Object]): Unit = value match {
    case null | _: String | _: java.lang.Number | _: java.lang.Boolean =>
    case _ =>
      val loop = above.exists(_ eq value)
      def item(name: Any, each: Object): Unit =
        refuseFormless(each, if (at.isEmpty) String.valueOf(name) else at + "." + name, value :: above)
      value match {
        case list: JList[_] if !loop =>
          list.asScala.zipWithIndex.foreach { case (each, i) => item(i, each.asInstanceOf[Object]) }
        case map: JMap[_, _] if !loop =>
          map.asInstanceOf[JMap[Object, Object]].forEach((name, each) => item(name, each))
        case _ =>
          throw new IllegalArgumentException(formless(value, at, loop))
      }
  }
}
