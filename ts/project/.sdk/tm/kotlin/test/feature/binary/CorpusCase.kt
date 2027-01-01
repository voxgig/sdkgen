package KOTLINPACKAGE.sdktest

// What a shared case of the binary feature writes as data, and how what is sent
// differs from it.

import java.lang.reflect.Modifier
import java.math.BigDecimal
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Collections
import java.util.IdentityHashMap
import java.util.Locale

import kotlin.math.roundToLong

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Utility
import KOTLINPACKAGE.utility.struct.Struct

private val BLOCK = ByteArray(65536) { i -> (i * 7 + (i shr 8)).toByte() }

private val WORD = Regex("#([A-Z]+)(\\d?)")

private val RESPONSE = Regex("^`(body.*)`$")

private val OWNERS = setOf(Class::class.java, SdkClient::class.java, ProjectNameSDK::class.java,
  Context::class.java, Utility::class.java)

@Suppress("UNCHECKED_CAST")
internal object CorpusCase {

  // The suite whose client says what this SDK has.
  val suite: BinaryTest by lazy { BinaryTest() }

  // A request as the transport of a case has it.
  class Got(val url: String, val method: String, val headers: Map<String, Any?>, val body: ByteArray)

  val ORIGIN: Map<String, Any?> = mapOf("api" to "https://api.example.test",
    "far" to "https://files.example.test", "other" to "https://other.example.test")

  // What stands for a value that a case says nothing of.
  val UNSAID = Any()

  fun merged(vararg maps: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (one in maps) (one as? Map<String, Any?>)?.let { out.putAll(it) }
    return out
  }

  fun list(node: Any?): List<Any?> = node as? List<Any?> ?: listOf()

  fun count(said: Any?): Long = (said as? Number)?.toLong() ?: 0

  // Each link's own signature, a secret by its length.
  fun signature(n: Int): String = "Zq8tLmW2xYb4Rk0c$n"

  private fun timeAs(form: String, at: Long): Any {
    val text = { pattern: String, ms: Long ->
      DateTimeFormatter.ofPattern(pattern, Locale.US).withZone(ZoneOffset.UTC).format(Instant.ofEpochMilli(ms))
    }
    return when (form) {
      "iso" -> text("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'", at)
      "seconds" -> at / 1000
      "millis" -> at
      "local" -> text("uuuu-MM-dd'T'HH:mm:ss", at)
      "offset" -> text("uuuu-MM-dd'T'HH:mm:ss'+02:00'", at + 7200000)
      "http" -> text("EEE, dd MMM uuuu HH:mm:ss 'GMT'", at)
      else -> throw IllegalArgumentException("no such form of a time: $form")
    }
  }

  // A case with each word replaced, as `#SIG1` by the signature of the first link, and
  // `{ in: 60 }` by a time so many seconds from `now`.
  fun filledIn(node: Any?, now: Long, wordOf: (String, Int) -> String?): Any? = when {
    node is String -> WORD.replace(node) { found ->
      val n = found.groupValues[2].toIntOrNull() ?: 0
      (if ("SIG" == found.groupValues[1]) signature(n) else wordOf(found.groupValues[1], n)) ?: found.value
    }
    node is List<*> -> node.mapTo(mutableListOf()) { filledIn(it, now, wordOf) }
    node !is Map<*, *> -> node
    node["in"] is Number -> timeAs((node["as"] ?: "iso").toString(),
      now + (1000 * (node["in"] as Number).toDouble()).roundToLong())
    else -> node.entries.associateTo(linkedMapOf<String, Any?>()) { (name, one) ->
      filledIn(name, now, wordOf) as String to filledIn(one, now, wordOf)
    }
  }

  // Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
  // `from` where and how many, else to the file's end.
  fun bytesOf(kase: Map<String, Any?>, body: Any?): ByteArray {
    val said = body as? Map<String, Any?> ?: return (body?.toString() ?: "").toByteArray()
    if (said.containsKey("json")) {
      return (" ".repeat(count(said["pad"]).toInt()) + text(said["json"])).toByteArray()
    }
    val from = count(said["from"]).toInt()
    val size = count(said["size"] ?: (count(member(kase["file"], "size")) - from)).toInt()
    return ByteArray(maxOf(0, size)) { i -> BLOCK[(from + i) % BLOCK.size] }
  }

  // A map with what a case states in place of its members, deep within it, where null
  // takes one out.
  fun changed(held: Any?, given: Any?): Any? {
    if (given !is Map<*, *>) return given
    val out = merged(held)
    for ((name, value) in given) {
      val made = changed(out[name], value)
      if (made == null) out.remove(name) else out[name as String] = made
    }
    return out
  }

  // What a map, a list or the record of a feature has by this name.
  fun member(node: Any?, name: String): Any? = when (node) {
    null -> null
    is Map<*, *> -> node[name]
    is List<*> -> name.toIntOrNull()?.let { node.getOrNull(it) }
    else -> fields(node)[name]
  }

  // The public properties of an object of this SDK, less the client that it belongs to.
  private fun fields(node: Any): Map<String, Any?> = node.javaClass.methods.filter {
    0 == it.parameterCount && !Modifier.isStatic(it.modifiers) && it.returnType !in OWNERS &&
      Regex("get[A-Z]\\w*").matches(it.name)
  }.associate { getter ->
    getter.name.substring(3).replaceFirstChar { it.lowercase() } to try {
      getter.apply { isAccessible = true }.invoke(node)
    } catch (err: ReflectiveOperationException) {
      null
    }
  }

  // A value as data: of an object of this SDK its public fields.
  private fun plain(node: Any?, within: MutableSet<Any>): Any? {
    val own = true == node?.javaClass?.name?.startsWith("KOTLINPACKAGE.")
    if (node is ByteArray) return String(node, Charsets.ISO_8859_1)
    if (node == null || node is Number || node is Boolean) return node
    if (!own && node !is Map<*, *> && node !is List<*>) return node.toString()
    if (!within.add(node)) return null
    val out: Any = if (node is List<*>) node.map { plain(it, within) }
    else ((node as? Map<*, *>) ?: fields(node)).entries
      .associateTo(linkedMapOf<String, Any?>()) { it.key.toString() to plain(it.value, within) }
    within.remove(node)
    return out
  }

  fun text(node: Any?): String =
    Struct.jsonify(plain(node, Collections.newSetFromMap(IdentityHashMap())), linkedMapOf("indent" to 0))

  fun quoted(err: Throwable): String = err.message + "\n" + err.stackTraceToString() +
    ((err as? SdkError)?.let { text(it.toMap()) } ?: "")

  // Whether two values are the same as data, whatever the kind of their numbers.
  fun same(got: Any?, want: Any?): Boolean = when {
    got is Number && want is Number -> 0 == BigDecimal(got.toString()).compareTo(BigDecimal(want.toString()))
    got is Map<*, *> && want is Map<*, *> -> got.keys == want.keys && got.keys.all { same(got[it], want[it]) }
    got is List<*> && want is List<*> -> got.size == want.size && got.indices.all { same(got[it], want[it]) }
    else -> got == want
  }

  // How a value differs from what a case says of it, if anything: a map names only
  // what the case is about, null is nothing, and `#ANY` is anything else.
  fun differs(got: Any?, want: Any?, at: String): List<String> = when {
    want === UNSAID -> listOf()
    want is Map<*, *> -> want.keys.flatMap { differs(member(got, it as String), want[it], "$at.$it") }
    want is List<*> -> want.indices.flatMap { differs(member(got, it.toString()), want[it], "$at.$it") }
    if ("#ANY" == want) got != null else same(got, want) -> listOf()
    else -> listOf(at + " is " + text(got) + ", not " + text(want))
  }

  // The words that a text does not have in their order, and those it is to lack.
  fun misses(text: String, has: Any?, lacks: Any?, at: String): List<String> {
    val out = mutableListOf<String>()
    var from = 0
    for (word in list(has).map { it.toString() }) {
      val found = text.indexOf(word, from)
      if (found < 0) out.add("$at lacks $word") else from = found + word.length
    }
    return out + list(lacks).filter { it.toString() in text }.map { "$at has $it" }
  }

  // The answer of an endpoint that has this for its record, where the model takes it from.
  fun recorded(point: Map<String, Any?>, record: Any?, headers: Map<String, Any?>): Map<String, Any?> {
    val res = RESPONSE.matchEntire(suite.sub(point, "transform")["res"].toString())
    val json = linkedMapOf<String, Any?>()
    RunnerSupport.place(json, res?.groupValues?.get(1) ?: "body", record, true)
    return linkedMapOf("headers" to merged(mapOf("content-type" to "application/json"), headers),
      "body" to mapOf("json" to json["body"]))
  }
}
