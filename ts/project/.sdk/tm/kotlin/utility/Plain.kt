package KOTLINPACKAGE.utility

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
import KOTLINPACKAGE.core.Entity
import KOTLINPACKAGE.utility.struct.Struct

/**
 * A value as the one JSON has for it: a date as ISO 8601 text, an enum or a
 * UUID as its text, an array, a set or a pair as a list, a Java record as a map
 * of its components. The same value where nothing in it changes, and one JSON
 * has no form for stays.
 */
fun plain(value: Any?): Any? = plainIn(value, IdentityHashMap())

// The forms hold each value the walk has reached: itself, until its form is
// known, so that one that holds itself ends the walk.
private fun plainIn(value: Any?, forms: IdentityHashMap<Any, Any?>): Any? {
  if (value == null || value is String || value is Number || value is Boolean ||
    value is BinarySource || value is ByteArray
  ) {
    return value
  }
  if (!forms.containsKey(value)) {
    forms[value] = value
    forms[value] = formOf(value, forms)
  }
  return forms[value]
}

private fun formOf(value: Any, forms: IdentityHashMap<Any, Any?>): Any? =
  textOf(value) ?: when (value) {
    is Map<*, *> -> plainMap(value, forms)
    is List<*> -> plainList(value, forms)
    is Entity -> plainIn(value.data(), forms)
    is Record -> components(value)?.let { plainMap(it, forms) } ?: value
    is Optional<*> -> plainIn(value.orElse(null), forms)
    else -> itemsOf(value)?.let { plainList(it, forms) } ?: numberOf(value)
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
private fun numberOf(value: Any): Any? = when (value) {
  is UByte -> value.toInt()
  is UShort -> value.toInt()
  is UInt -> value.toLong()
  is ULong -> BigInteger(value.toString())
  is Year -> value.value
  is OptionalInt -> if (value.isPresent) value.asInt else null
  is OptionalLong -> if (value.isPresent) value.asLong else null
  is OptionalDouble -> if (value.isPresent) value.asDouble else null
  else -> value
}

private fun plainMap(map: Map<*, *>, forms: IdentityHashMap<Any, Any?>): Map<*, *> {
  val items = map.mapValues { (_, value) -> plainIn(value, forms) }
  val same = map is MutableMap<*, *> && map.keys.all { it is String } &&
    items.all { (key, value) -> value === map[key] }
  return if (same) map else items.mapKeysTo(linkedMapOf()) { (key, _) -> nameOf(key) }
}

private fun plainList(list: List<*>, forms: IdentityHashMap<Any, Any?>): List<*> {
  val items = list.map { plainIn(it, forms) }
  return if (items.indices.all { items[it] === list[it] }) list else items
}

private fun nameOf(key: Any?): String = plain(key).toString()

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
  val held = plain(value)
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
 * goes out. A null stays, since it drops the client's header of its name.
 */
fun headerMap(value: Any?): MutableMap<String, Any?>? =
  nameMap(value)?.mapValuesTo(linkedMapOf()) { (name, item) -> item?.let { headerText(name, it) } }

fun headerText(name: String, value: Any?): String =
  simpleItems(value).joinToString(if (name.equals("cookie", ignoreCase = true)) "; " else ",") { wireText(it) }

/** The text that goes out. Struct's own takes a number through a double. */
fun wireText(value: Any?): String {
  val num = (value as? Number)?.toDouble() ?: 0.0
  return if (Math.abs(num) in 1e15..Double.MAX_VALUE) Struct.jsonify(value) else Struct.stringify(value)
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

/** A plain body's JSON text. An IllegalArgumentException names the first value JSON has no form for. */
internal fun jsonBody(value: Any?): String {
  refuseFormless(value, "", null)
  return Struct.jsonify(value, mapOf("indent" to 0))
}

/** Whether a plain value is of one of JSON's own types. */
internal fun hasForm(value: Any?): Boolean =
  value == null || value is String || value is Number || value is Boolean || value is Map<*, *> || value is List<*>

internal fun formless(value: Any, at: String, loop: Boolean): String =
  "request body: the value" + (if (at.isEmpty()) "" else " of \"$at\"") +
    " has no JSON form (" + (if (loop) "a circular reference" else value.javaClass.typeName) + ")"

// The values a walk is inside: one met again holds itself.
private class Above(val value: Any, val above: Above?) {
  fun holds(other: Any): Boolean = generateSequence(this) { it.above }.any { it.value === other }
}

private fun refuseFormless(value: Any?, at: String, above: Above?) {
  if (value == null || value is String || value is Number || value is Boolean) {
    return
  }
  val loop = true == above?.holds(value)
  if (loop || !Struct.isnode(value)) {
    throw IllegalArgumentException(formless(value, at, loop))
  }
  val within = Above(value, above)
  val items = if (value is List<*>) value.withIndex().map { it.index to it.value } else (value as Map<*, *>).toList()
  for ((name, item) in items) {
    refuseFormless(item, if (at.isEmpty()) "$name" else "$at.$name", within)
  }
}
