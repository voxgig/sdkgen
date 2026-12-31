package SCALAPACKAGE.utility

import java.net.http.HttpHeaders
import java.time.{LocalDateTime, LocalTime, OffsetDateTime, OffsetTime, Year, ZoneId, ZonedDateTime}
import java.time.format.DateTimeFormatter.{ISO_LOCAL_DATE_TIME, ISO_LOCAL_TIME, ISO_OFFSET_DATE_TIME, ISO_OFFSET_TIME}
import java.time.temporal.{TemporalAccessor, TemporalAmount}
import java.util.{ArrayList, IdentityHashMap, LinkedHashMap, List => JList, Map => JMap}
import scala.concurrent.duration.FiniteDuration
import scala.jdk.CollectionConverters._

import SCALAPACKAGE.core.{BinarySource, BinarySourceBase, Entity, Helpers}
import SCALAPACKAGE.utility.struct.Struct

object Plain {

  /** A value as the one JSON has for it: a date as ISO 8601 text, an enum case
    * or a UUID as its text, an array, a collection or a tuple as a list, a case
    * class as a map of its members, an Option as its value. The same value where
    * nothing in it changes, and one JSON has no form for stays. So does a case
    * class with a text of its own, which a URL and a header send. In a body it is
    * its members.
    */
  def plain(value: Any): Object = plainIn(value.asInstanceOf[Object], new Walk(own => own))

  /** The same for a whole match or record, which is read for its names. */
  def plainRecord(value: Any): Object = {
    val root = value.asInstanceOf[Object]
    plainIn(root, new Walk(own => own, root))
  }

  /** A value as the server that gets it in a URL reads it. */
  def sentForm(value: Any): Object = plainIn(value.asInstanceOf[Object], new Walk(own => own.toString))

  def bodyForm(value: Any): Object = plainIn(value.asInstanceOf[Object], new Walk(null))

  // Stands where a value holds itself, so that no later walk runs on and on.
  private object Loop { override def toString: String = "a circular reference" }

  // The forms hold what a walk has reached: the loop until a form is known, and
  // from then on where that form holds a loop, so what the walk gives never
  // outgrows what it was given.
  private class Walk(own: Object => Object, root: Object = null) {
    val forms = new IdentityHashMap[Object, Object]()
    forms.put(Loop, Loop)
    var loops = 0
    var formless = false

    // Whether a value goes out as the text it has, and not as what it holds.
    def isOwn(value: Object): Boolean = own != null && !(value eq root) && hasText(value)
    def ownForm(value: Object): Object = own(value)

    // JSON has no form for this one, which stays.
    def leave(value: Object): Object = { formless = true; value }
  }

  // The toString that Object has says nothing of a value, nor does a function's,
  // or the one the compiler gives a case class, its name with its members.
  private def hasText(value: Object): Boolean = value match {
    case _: BinarySourceBase => false
    case _ if (value eq Loop) || Binary.isBytes(value) || Binary.isStream(value) => false
    case parts: Product =>
      isSmall(parts) && value.toString != parts.productIterator.mkString(parts.productPrefix + "(", ",", ")")
    case _ => value.getClass.getMethod("toString").getDeclaringClass != classOf[Object] &&
      !value.toString.matches("<function[0-9]+>")
  }

  // Whether a text of every member ends, and soon.
  private def isSmall(value: Any, levels: Int = 4): Boolean = {
    def all(items: IterableOnce[Any]): Boolean = 0 < levels &&
      items.iterator.zipWithIndex.forall { case (item, i) => i < 20 && isSmall(item, levels - 1) }
    value match {
      case map: JMap[_, _] => all(map.asInstanceOf[JMap[Any, Any]].asScala)
      case items: java.util.Collection[_] => all(items.asInstanceOf[java.util.Collection[Any]].asScala)
      case items: Iterable[_] => all(items)
      case parts: Product => all(parts.productIterator)
      case _ => true
    }
  }

  private def plainIn(value: Object, walk: Walk): Object = value match {
    case number: BigDecimal => number.bigDecimal
    case number: BigInt => number.bigInteger
    case _: java.lang.Number => value
    case _ if settled(value) => value
    case _ if walk.forms.containsKey(value) =>
      val met = walk.forms.get(value)
      if (met eq Loop) {
        walk.loops += 1
        walk.formless = true
      }
      met
    case _ =>
      walk.forms.put(value, Loop)
      val before = walk.loops
      val text = textOf(value)
      val form = if (text != null) text else plainParts(value, walk)
      if (before == walk.loops) walk.forms.put(value, form)
      form
  }

  // Whether JSON has a value as it is: a scalar, or a few levels of maps and
  // lists of them. Most of a body is that, so a walk does not remember one.
  def settled(value: Object, levels: Int = 4): Boolean = isScalar(value) || 0 < levels && (value match {
    case map: JMap[_, _] =>
      map.asInstanceOf[JMap[Object, Object]].asScala.forall { case (key, item) =>
        key.isInstanceOf[String] && settled(item, levels - 1)
      }
    case list: JList[_] => list.asInstanceOf[JList[Object]].asScala.forall(settled(_, levels - 1))
    case _ => false
  })

  // Scala's own large numbers go out as Java's.
  private def isScalar(value: Object): Boolean = value match {
    case null | _: String | _: java.lang.Boolean => true
    case _: BigDecimal | _: BigInt => false
    case _ => value.isInstanceOf[java.lang.Number]
  }

  private def plainParts(value: Object, walk: Walk): Object = value match {
    case _: Array[Byte] | _: BinarySource => walk.leave(value)
    case map: JMap[_, _] => plainMap(map.asInstanceOf[JMap[Object, Object]], walk)
    case map: scala.collection.Map[_, _] => plainMap(mapOf(map), walk)
    case list: JList[_] => plainList(list.asInstanceOf[JList[Object]], walk)
    case option: Option[_] => plainIn(option.getOrElse(null).asInstanceOf[Object], walk)
    case option: java.util.Optional[_] => plainIn(option.asInstanceOf[java.util.Optional[Object]].orElse(null), walk)
    case year: Year => java.lang.Integer.valueOf(year.getValue)
    case entity: Entity => plainIn(entity.data(), walk)
    case items: java.util.Collection[_] => plainList(listOf(items.asScala), walk)
    case items: IterableOnce[_] => plainList(listOf(items), walk)
    case tuple: Tuple => plainList(listOf(tuple.productIterator), walk)
    case _ if value.getClass.isArray =>
      plainList(listOf(Iterator.tabulate(java.lang.reflect.Array.getLength(value))(java.lang.reflect.Array.get(value, _))), walk)
    case named: Product if nameless(named) => named.toString
    case _ if walk.isOwn(value) => walk.ownForm(value)
    case record: Product => plainMap(mapOf(record.productElementNames.zip(record.productIterator)), walk)
    case _ => walk.leave(value)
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

  private def plainMap(map: JMap[Object, Object], walk: Walk): Object = {
    var out: LinkedHashMap[String, Object] = null
    if (map.keySet.asScala.exists(key => !key.isInstanceOf[String])) out = new LinkedHashMap()
    map.forEach((key, value) => {
      val item = plainIn(value, walk)
      if (out == null && !(item eq value)) out = new LinkedHashMap(map.asInstanceOf[JMap[String, Object]])
      if (out != null) out.put(nameOf(key), item)
    })
    if (out == null) map else out
  }

  private def plainList(list: JList[Object], walk: Walk): Object = {
    var out: ArrayList[Object] = null
    var i = 0
    list.forEach(value => {
      val item = plainIn(value, walk)
      if (!(item eq value)) {
        if (out == null) out = new ArrayList[Object](list)
        out.set(i, item)
      }
      i += 1
    })
    if (out == null) list else out
  }

  private def nameOf(key: Any): String = key match {
    case name: String => name
    case _ => String.valueOf(plain(key))
  }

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
    case _ => plainRecord(value) match {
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
    * goes out. A null stays, since it drops the client's header of its name, and
    * so does a value without a text, for the call to refuse.
    */
  def headerMap(value: Any): JMap[String, Object] = {
    val held = nameMap(value)
    if (held == null) return null
    val out = new LinkedHashMap[String, Object]()
    held.forEach((name, item) =>
      out.put(name, if (item == null || textless(item, name, false) != null) item else headerText(name, item)))
    out
  }

  def headerText(name: String, value: Object): String =
    MakeUrl.simpleItems(value).map(wireText)
      .mkString(if ("cookie".equalsIgnoreCase(name)) "; " else ",")

  /** The text that goes out: a value's own, or the JSON text of a list or a map. */
  def wireText(value: Object): String = value match {
    case num: java.lang.Number => numberText(num)
    case _: JMap[_, _] | _: JList[_] =>
      val walk = new Walk(null)
      val form = plainIn(value, walk)
      if (walk.formless) "" else Struct.jsonify(form, java.util.Map.of("indent", 0))
    case _ => Struct.stringify(value)
  }

  /** A number as JavaScript writes it: an exponent only below 0.000001 and from 1e21 on. */
  def numberText(num: java.lang.Number): String = {
    val text = num.toString.toLowerCase(java.util.Locale.ROOT)
    num match {
      case dec: BigDecimal => numberText(dec.bigDecimal)
      case dec: java.math.BigDecimal =>
        val point = dec.precision - dec.scale
        if (0 == dec.signum || -6 < point && point <= 21) dec.toPlainString else text
      case _ =>
        val value = if (num.isInstanceOf[java.lang.Float]) num.toString.toDouble else num.doubleValue
        if (!java.lang.Double.isFinite(value)) num.toString
        else if (text.matches("-?[0-9]+")) text else Struct.jsonify(value)
    }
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

  def formless(value: Object, at: String = ""): String =
    "request body: the value" + (if (at.isEmpty) "" else " of \"" + at + "\"") + " has no JSON form (" + kindOf(value) + ")"

  private def kindOf(value: Object): String = if (value eq Loop) Loop.toString else value.getClass.getTypeName

  /** What of an argument a path, a query, a header or a cookie has no text for,
    * in the words of the call's refusal. Null where it has one for all of it. An
    * item goes out by its own text, what is deeper as JSON. In a deepObject's
    * map, so does an item of a flat list.
    */
  def textless(passed: Object, name: String, deep: Boolean): String = {
    val value = plain(passed)
    def found(item: Object, at: String): String =
      if (deep && value.isInstanceOf[JMap[_, _]] && isFlat(item)) textless(item, at, false) else textlessItem(item, at)
    namedItems(value) match {
      case null => textlessItem(value, name)
      case items => items.iterator.map { case (key, item) => found(item, name + "." + key) }.find(_ != null).orNull
    }
  }

  /** Whether a value is a list that holds no list or map. */
  def isFlat(value: Object): Boolean = value match {
    case list: JList[_] => !list.toArray.exists(item => item.isInstanceOf[JList[_]] || item.isInstanceOf[JMap[_, _]])
    case _ => false
  }

  private def textlessItem(value: Object, at: String): String =
    if (!hasForm(value) && hasText(value)) null
    else firstFormless(bodyForm(value), at) match {
      case Some((place, found)) => "the value of \"" + place + "\" has no text (" + kindOf(found) + ")"
      case None => null
    }

  // The items of a list or a map, by the positions or the names they have in it.
  private def namedItems(value: Object): Seq[(String, Object)] = value match {
    case list: JList[_] => list.toArray.toSeq.zipWithIndex.map { case (item, i) => (i.toString, item) }
    case map: JMap[_, _] =>
      map.asInstanceOf[JMap[Object, Object]].asScala.toSeq.map { case (name, item) => (String.valueOf(name), item) }
    case _ => null
  }

  // The first value that JSON has no form for, by its place.
  private def firstFormless(value: Object, at: String): Option[(String, Object)] = namedItems(value) match {
    case null => if (isScalar(value)) None else Some((at, value))
    case items =>
      items.iterator.map { case (name, item) => firstFormless(item, if (at.isEmpty) name else at + "." + name) }
        .find(_.isDefined).flatten
  }

  /** A body's JSON text, or a value that JSON has no form for as a whole, which
    * is the transport's to send where the body is not declared to be JSON. An
    * IllegalArgumentException names the first value JSON has no form for.
    */
  def jsonBody(body: Object, declared: Boolean): Object = {
    val walk = new Walk(null)
    val value = plainIn(body, walk)
    if (walk.formless) {
      if (!declared && !hasForm(value) && !value.isInstanceOf[BinarySource]) return value
      refuseFormless(value, "")
    }
    Struct.jsonify(value, java.util.Map.of("indent", 0))
  }

  private def hasForm(value: Object): Boolean =
    isScalar(value) || value.isInstanceOf[JMap[_, _]] || value.isInstanceOf[JList[_]]

  private def refuseFormless(value: Object, at: String): Unit = firstFormless(value, at) match {
    case Some((place, found)) => throw new IllegalArgumentException(formless(found, place))
    case None =>
  }

  /** The fields of a form or a multipart body, or its files, as the values JSON
    * has. A file may hold a stream, which is its encoder's to refuse or to send.
    * An IllegalArgumentException names the first value JSON has no form for.
    */
  def formFields(passed: Object, files: Boolean): JMap[String, Object] = {
    val fields = Helpers.toMapAny(bodyForm(passed))
    if (fields == null) return new LinkedHashMap[String, Object]()
    def refuse(item: Object, at: String): Unit = item match {
      case _: BinarySourceBase =>
      case _ => if (!Binary.isBytes(item) && !(files && Binary.isStream(item))) refuseFormless(item, at)
    }
    for ((name, value) <- namedItems(fields)) value match {
      case list: JList[_] => namedItems(list).foreach { case (i, item) => refuse(item, name + "." + i) }
      case _ => refuse(value, name)
    }
    fields
  }
}
