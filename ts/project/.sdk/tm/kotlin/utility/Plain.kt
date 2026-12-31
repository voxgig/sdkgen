package KOTLINPACKAGE.utility

import java.lang.reflect.Modifier
import java.math.BigDecimal
import java.math.BigInteger
import java.net.URI
import java.net.URL
import java.net.http.HttpHeaders
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.OffsetDateTime
import java.time.OffsetTime
import java.time.Year
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.TemporalAccessor
import java.time.temporal.TemporalAmount
import java.util.Calendar
import java.util.Currency
import java.util.Date
import java.util.IdentityHashMap
import java.util.Optional
import java.util.OptionalDouble
import java.util.OptionalInt
import java.util.OptionalLong
import java.util.UUID
import kotlin.time.Duration

import KOTLINPACKAGE.core.BinarySource
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Entity
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.utility.struct.Struct

/**
 * A value as the one JSON has for it: a date as ISO 8601 text, an enum or a
 * UUID as its text, an array, a set or a pair as a list, a Java record as a map
 * of its components. The same value where nothing in it changes, and one JSON
 * has no form for stays. So does a Java record with a text of its own, which a
 * URL and a header send. In a body it is its components.
 */
fun plain(value: Any?): Any? = plainIn(value, Walk({ it }))

/** The same for a whole match or record, which is read for its names. */
fun plainRecord(value: Any?): Any? = plainIn(value, Walk({ it }, value))

/** A value as the server that gets it in a URL reads it. */
fun sentForm(value: Any?): Any? = plainIn(value, Walk({ it.toString() }))

fun bodyForm(value: Any?): Any? = plainIn(value, Walk(null))

// Stands where a value holds itself, so that no later walk runs on and on.
internal object Loop {
  override fun toString(): String = "a circular reference"
}

// One reading of a value. The forms hold what it has reached: the loop until a
// form is known, and from then on where that form holds a loop, so what a walk
// gives never outgrows what it was given.
private class Walk(val own: ((Any) -> Any)?, val root: Any? = null) {
  val forms = IdentityHashMap<Any, Any?>().apply { put(Loop, Loop) }
  var loops = 0
  var formless = false

  // What a value with a text of its own becomes. Null where it is what it holds.
  fun ownForm(value: Any): Any? = if (value !== root && hasText(value)) own?.invoke(value) else null

  // JSON has no form for this one, which stays.
  fun leave(value: Any): Any = value.also { formless = true }
}

// The toString that Any has says nothing of the value, that of a function names
// its type, and the one a Java record gets from the compiler, which is final,
// names its components.
private fun hasText(value: Any): Boolean = value !is Function<*> && value !is BinarySourceBase &&
  !Sources.isBytes(value) && !Sources.isStream(value) && value.javaClass.getMethod("toString").let {
    it.declaringClass != Any::class.java && !(value is Record && Modifier.isFinal(it.modifiers))
  }

private fun plainIn(value: Any?, walk: Walk): Any? {
  if (value == null || settled(value)) {
    return value
  }
  if (walk.forms.containsKey(value)) {
    val met = walk.forms[value]
    if (met === Loop) {
      walk.loops++
      walk.formless = true
    }
    return met
  }
  walk.forms[value] = Loop
  val before = walk.loops
  val form = formOf(value, walk)
  if (before == walk.loops) {
    walk.forms[value] = form
  }
  return form
}

// Whether JSON has a value as it is: a scalar, or a few levels of maps and lists
// of them. Most of a body is that, so a walk does not remember one.
internal fun settled(value: Any?, levels: Int = 4): Boolean = isScalar(value) || 0 < levels && when (value) {
  is Map<*, *> -> value is MutableMap<*, *> && value.all { (name, item) -> name is String && settled(item, levels - 1) }
  is List<*> -> value.all { settled(it, levels - 1) }
  else -> false
}

private fun isScalar(value: Any?): Boolean =
  value == null || value is String || value is Number || value is Boolean

private fun formOf(value: Any, walk: Walk): Any? =
  textOf(value) ?: when (value) {
    is Map<*, *> -> plainMap(value, walk)
    is List<*> -> plainList(value, walk)
    is Entity -> plainIn(value.data(), walk)
    is Optional<*> -> plainIn(value.orElse(null), walk)
    is BinarySource, is ByteArray -> walk.leave(value)
    is Record -> walk.ownForm(value) ?: components(value)?.let { plainMap(it, walk) } ?: walk.leave(value)
    else -> itemsOf(value)?.let { plainList(it, walk) } ?: numberOf(value, walk)
  }

private fun itemsOf(value: Any): List<Any?>? = when (value) {
  is Collection<*> -> value.toList()
  is Sequence<*> -> value.toList()
  is Pair<*, *> -> value.toList()
  is Triple<*, *, *> -> value.toList()
  is Map.Entry<*, *> -> listOf(value.key, value.value)
  else -> if (!value.javaClass.isArray) null
    else List(java.lang.reflect.Array.getLength(value)) { java.lang.reflect.Array.get(value, it) }
}

// Kotlin's own numbers and Java's optional ones, which are no Number.
private fun numberOf(value: Any, walk: Walk): Any? = when (value) {
  is UByte -> value.toInt()
  is UShort -> value.toInt()
  is UInt -> value.toLong()
  is ULong -> BigInteger(value.toString())
  is Year -> value.value
  is OptionalInt -> if (value.isPresent) value.asInt else null
  is OptionalLong -> if (value.isPresent) value.asLong else null
  is OptionalDouble -> if (value.isPresent) value.asDouble else null
  else -> walk.ownForm(value) ?: walk.leave(value)
}

@Suppress("UNCHECKED_CAST")
private fun plainMap(map: Map<*, *>, walk: Walk): Map<*, *> {
  val named = map is MutableMap<*, *> && map.keys.all { it is String }
  var out: MutableMap<String, Any?>? = if (named) null else linkedMapOf()
  for ((key, value) in map) {
    val item = plainIn(value, walk)
    if (out == null && item !== value) {
      out = LinkedHashMap(map as Map<String, Any?>)
    }
    out?.put(nameOf(key), item)
  }
  return out ?: map
}

private fun plainList(list: List<*>, walk: Walk): List<*> {
  var out: MutableList<Any?>? = null
  for ((i, value) in list.withIndex()) {
    val item = plainIn(value, walk)
    if (item !== value) {
      out = (out ?: list.toMutableList()).also { it[i] = item }
    }
  }
  return out ?: list
}

private fun nameOf(key: Any?): String = if (key is String) key else plain(key).toString()

// Null where the value has no text form of its own.
private fun textOf(value: Any): String? = when (value) {
  is CharSequence, is Char, is Enum<*>, is UUID, is URI, is URL, is Currency -> value.toString()
  is CharArray -> value.concatToString()
  is Duration -> value.toIsoString()
  else -> dateText(value)
}

// The toString of a time leaves out seconds that are zero, and that of a zoned
// one adds the zone's name.
private fun dateText(value: Any): String? = when (value) {
  is LocalTime -> value.format(DateTimeFormatter.ISO_LOCAL_TIME)
  is LocalDateTime -> value.format(DateTimeFormatter.ISO_LOCAL_DATE_TIME)
  is OffsetTime -> value.format(DateTimeFormatter.ISO_OFFSET_TIME)
  is OffsetDateTime -> value.format(DateTimeFormatter.ISO_OFFSET_DATE_TIME)
  is ZonedDateTime -> value.format(DateTimeFormatter.ISO_OFFSET_DATE_TIME)
  is Calendar -> dateText(OffsetDateTime.ofInstant(value.toInstant(), value.timeZone.toZoneId()))
  is Date -> instantText(value)
  is Year -> null
  is TemporalAccessor, is TemporalAmount, is ZoneId -> value.toString()
  // kotlinx-datetime and kotlin.time.Instant, which this SDK does not require.
  else -> value.javaClass.name.let { name ->
    if (name.startsWith("kotlinx.datetime.") || "kotlin.time.Instant" == name) value.toString() else null
  }
}

// java.sql's Date and Time have no instant, and an ISO text of their own.
private fun instantText(value: Date): String = try {
  value.toInstant().toString()
} catch (err: UnsupportedOperationException) {
  value.toString()
}

// Null where the components can't be read from here, as in a closed module.
private fun components(value: Record): Map<String, Any?>? = try {
  value.javaClass.recordComponents.associate {
    it.accessor.isAccessible = true
    it.name to it.accessor.invoke(value)
  }
} catch (err: ReflectiveOperationException) {
  null
} catch (err: RuntimeException) {
  null
}

/** Names with their values, from any map or a list of pairs. Null for anything else. */
@Suppress("UNCHECKED_CAST")
fun nameMap(value: Any?): MutableMap<String, Any?>? {
  if (value is HttpHeaders) {
    return value.map().mapValuesTo(linkedMapOf()) { (_, values) -> values.joinToString(", ") }
  }
  val held = plainRecord(value)
  if (held !is List<*>) {
    return held as? MutableMap<String, Any?>
  }
  val pairs = held.filterIsInstance<List<*>>().filter { 2 == it.size }
  if (pairs.size < held.size) {
    return null
  }
  return pairs.groupBy({ nameOf(it[0]) }, { it[1] })
    .mapValuesTo(linkedMapOf()) { (_, values) -> if (1 == values.size) values[0] else values }
}

/**
 * The names and values of a call's own headers, each value as the text that
 * goes out. A null stays, since it drops the client's header of its name, and so
 * does a value without a text, for the call to refuse.
 */
fun headerMap(value: Any?): MutableMap<String, Any?>? = nameMap(value)?.mapValuesTo(linkedMapOf()) { (name, item) ->
  if (item == null || textless(item, name) != null) item else headerText(name, item)
}

fun headerText(name: String, value: Any?): String =
  simpleItems(value).joinToString(if (name.equals("cookie", ignoreCase = true)) "; " else ",") { wireText(it) }

/** The text that goes out: a value's own, or the JSON text of a list or a map. */
fun wireText(value: Any?): String {
  if (value is Number) {
    return numberText(value)
  }
  if (value !is Map<*, *> && value !is List<*>) {
    return Struct.stringify(value)
  }
  val walk = Walk(null)
  val form = plainIn(value, walk)
  return if (walk.formless) "" else Struct.jsonify(form, mapOf("indent" to 0))
}

/** A number as JavaScript writes it: an exponent only below 0.000001 and from 1e21 on. */
internal fun numberText(num: Number): String {
  val text = num.toString()
  if (num is BigDecimal) {
    val point = num.precision() - num.scale()
    return if (0 == num.signum() || point in -5..21) num.toPlainString() else text.lowercase()
  }
  val value = if (num is Float) text.toDouble() else num.toDouble()
  return if (text.matches(Regex("-?[0-9]+")) || !value.isFinite()) text else Struct.jsonify(value)
}

/**
 * A raw request's arguments as the pipeline reads them: its headers, query and
 * params as maps, and its path and method as text. The path takes a query given
 * as text. An IllegalArgumentException names an argument that is none of these.
 */
fun directArgs(given: Map<String, Any?>?): MutableMap<String, Any?> {
  val out = LinkedHashMap(given.orEmpty())
  val query = out["query"]?.let { textual(it) }
  val path = textual(out["path"] ?: "").toString()
  out["path"] = if (query is String) withQuery(path, query.removePrefix("?").removePrefix("&")) else path
  if (query is String) {
    out.remove("query")
  }
  out["method"]?.let { out["method"] = textual(it).toString() }

  for (name in listOf("headers", "query", "params")) {
    val held = out[name] ?: continue
    out[name] = nameMap(held) ?: throw IllegalArgumentException(
      "raw request: \"$name\" takes names with their values, got ${held.javaClass.typeName}")
  }
  return out
}

private fun textual(value: Any): Any = if (value is String) value else textOf(value) ?: value

private fun withQuery(path: String, text: String): String {
  if (text.isEmpty()) {
    return path
  }
  val (route, query, fragment) = partUrl(path)
  val join = if (query.isEmpty()) "?" else if (query.last() in "?&") "" else "&"
  return route + query + join + text + fragment
}

/**
 * A body's JSON text, or a value that JSON has no form for as a whole, which is
 * the transport's to send where the body is not declared to be JSON. An
 * IllegalArgumentException names the first value JSON has no form for.
 */
internal fun jsonBody(body: Any?, declared: Boolean): Any {
  val walk = Walk(null)
  val value = plainIn(body, walk)
  if (walk.formless) {
    if (value != null && !declared && !Struct.isnode(value) && value !is BinarySource) {
      return value
    }
    refuseFormless(value, "")
  }
  return Struct.jsonify(value, mapOf("indent" to 0))
}

internal fun formless(value: Any, at: String): String =
  "request body: the value" + (if (at.isEmpty()) "" else " of \"$at\"") + " has no JSON form (${kindOf(value)})"

private fun kindOf(value: Any): String = if (value === Loop) "$Loop" else value.javaClass.typeName

/**
 * What of an argument a path, a query, a header or a cookie has no text for, in
 * the words of the call's refusal. Null where it has one for all of it. An item
 * goes out by its own text, what is deeper as JSON. In a deepObject's map, so
 * does an item of a flat list.
 */
internal fun textless(given: Any?, name: String, deep: Boolean = false): String? {
  val value = plain(given)
  val items = namedItems(value) ?: return textlessItem(value, name)
  return items.firstNotNullOfOrNull { (key, item) ->
    if (deep && value is Map<*, *> && isFlat(item)) textless(item, "$name.$key") else textlessItem(item, "$name.$key")
  }
}

// Whether a value is a list that holds no list or map.
internal fun isFlat(value: Any?): Boolean = value is List<*> && value.none { it is List<*> || it is Map<*, *> }

private fun textlessItem(value: Any?, at: String): String? {
  if (value != null && value !== Loop && namedItems(value) == null && hasText(value)) {
    return null
  }
  val (place, found) = firstFormless(bodyForm(value), at) ?: return null
  return "the value of \"$place\" has no text (${kindOf(found)})"
}

// The items of a list or a map, by the positions or the names they have in it.
private fun namedItems(value: Any?): List<Pair<String, Any?>>? = when (value) {
  is List<*> -> value.withIndex().map { "${it.index}" to it.value }
  is Map<*, *> -> value.map { "${it.key}" to it.value }
  else -> null
}

// The first value that JSON has no form for, by its place.
private fun firstFormless(value: Any?, at: String): Pair<String, Any>? {
  if (value == null || isScalar(value)) {
    return null
  }
  val items = namedItems(value) ?: return at to value
  return items.firstNotNullOfOrNull { (name, item) -> firstFormless(item, if (at.isEmpty()) name else "$at.$name") }
}

private fun refuseFormless(value: Any?, at: String) {
  firstFormless(value, at)?.let { (place, found) -> throw IllegalArgumentException(formless(found, place)) }
}

/**
 * The fields of a form or a multipart body, or its files, as the values JSON
 * has. A file may hold a stream, which is its encoder's to refuse or to send. An
 * IllegalArgumentException names the first value JSON has no form for.
 */
internal fun formFields(given: Any?, files: Boolean): Map<String, Any?> {
  val fields = Helpers.toMapAny(bodyForm(given)) ?: return linkedMapOf()
  for ((name, value) in fields) {
    val items = if (value is List<*>) namedItems(value)!!.map { "$name.${it.first}" to it.second } else listOf(name to value)
    for ((at, item) in items) {
      if (!Sources.isBytes(item) && item !is BinarySourceBase && !(files && Sources.isStream(item))) {
        refuseFormless(item, at)
      }
    }
  }
  return fields
}
