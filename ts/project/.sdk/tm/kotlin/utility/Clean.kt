package KOTLINPACKAGE.utility

import java.io.InputStream
import java.io.PrintWriter
import java.io.Reader
import java.io.StringWriter
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.util.Base64
import java.util.IdentityHashMap

import KOTLINPACKAGE.core.BinarySource
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Entity
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Operation
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.Schema
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.utility.struct.Struct

// Everything that leaves the pipeline passes through clean; inside it data
// stays raw, so a hook can still read the header it must add to. See
// docs/explanation/secret-redaction.md.

private const val MAXDEPTH = 32
private const val CIRCULAR = "[circular]"

// What a copy does not enter: the values it is within, and each it cut short,
// as the ways through many that all hold one another are countless.
private class Seen {
  val held = IdentityHashMap<Any, Boolean>()
  var cuts = 0
}

// The key of what stands in for a body of bytes; its value is the kind.
private const val BINARY = "binary\$"

// A live body of this call that is bytes, and its type. A response read as
// text does not say how many bytes it was, so it is not sized.
private class BinaryBody(val live: List<Any>, val type: String?, val sized: Boolean) {
  // The same object, or for a string an equal one.
  fun holds(v: Any): Boolean = live.any { it === v || (v is String && v == it) }
}

// The clean registry: built by makeOptions from the raw input, grown by
// cleanAdd for as long as the client lives (features register later).
class CleanConfig(
  val active: Boolean,
  val keys: MutableList<String>,
  val values: MutableList<String>,
  val mask: String,
  val hint: Int,
  val min: Int,
) {
  // The options map this sits in can itself be printed; the registry never is.
  override fun toString(): String = "CleanConfig(active=$active)"
}

private fun normkey(key: Any?): String {
  return key.toString().lowercase().replace("-", "").replace("_", "")
}

// The names a list of keys gives, each as a key is compared.
private fun cleanKeys(keys: Any?): MutableList<String> =
  cleanValues(keys).map { normkey(it) }.filter { "" != it }.toMutableList()

fun cleanValues(values: Any?): List<String> =
  if (values is List<*>) values.filterIsInstance<String>() else listOf()

private fun count(v: Any?, dflt: Int): Int {
  val n = (v as? Number)?.toDouble() ?: return dflt
  return if (n == Math.floor(n) && 0 <= n && n <= Int.MAX_VALUE) n.toInt() else dflt
}

/** Each clean setting's default: the table's where the spec holds a type, else the spec's. */
fun cleanDefaults(): Map<String, Any?> =
  listOf("active", "keys", "values", "mask", "hint", "min").associateWithTo(linkedMapOf()) { key ->
    val entry = Option.OPTION["clean.$key"]
    entry?.default ?: Option.walk(Schema.optspec, entry?.path ?: "clean.$key")
  }

fun makeCleanConfig(cleanopts: Any?): CleanConfig {
  val opts = Helpers.toMapAny(cleanopts) ?: linkedMapOf()
  return CleanConfig(
    active = false != opts["active"],
    keys = cleanKeys(opts["keys"]),
    values = mutableListOf(),
    mask = (opts["mask"] as? String) ?: "[redacted]",
    hint = count(opts["hint"], 0),
    min = Math.max(1, count(opts["min"], 4)),
  )
}

// A context without a registry (makeError accepts a bare one) still masks by
// the defaults.
internal fun cleanConfig(ctx: Context?): CleanConfig {
  val cfg = ctx?.cleancfg
  if (cfg is CleanConfig) {
    return cfg
  }
  return makeCleanConfig(cleanDefaults())
}

// encodeURIComponent, byte for byte: URLEncoder differs on space and `~!'()*`.
private fun percentEncode(value: String): String {
  val out = StringBuilder()
  for (b in value.toByteArray(StandardCharsets.UTF_8)) {
    val c = b.toInt() and 0xff
    val ch = c.toChar()
    if ((ch in 'A'..'Z') || (ch in 'a'..'z') || (ch in '0'..'9') || "-_.!~*'()".indexOf(ch) >= 0) {
      out.append(ch)
    } else {
      out.append('%').append(String.format("%02X", c))
    }
  }
  return out.toString()
}

// The encoded forms a value travels in.
private fun forms(value: String): List<String> {
  val out = mutableListOf(value)
  fun add(s: String) {
    if ("" != s && !out.contains(s)) {
      out.add(s)
    }
  }
  try {
    add(Base64.getEncoder().encodeToString(value.toByteArray(StandardCharsets.UTF_8)))
  } catch (e: RuntimeException) {
  }
  try {
    add(percentEncode(value))
  } catch (e: RuntimeException) {
  }
  try {
    val json = Struct.jsonify(value)
    if (json.length >= 2) {
      add(json.substring(1, json.length - 1))
    }
  } catch (e: RuntimeException) {
  }
  return out
}

internal fun registerValue(cfg: CleanConfig, value: Any?) {
  if (value !is String || value.length < cfg.min) {
    return
  }
  synchronized(cfg) {
    var changed = false
    for (form in forms(value)) {
      if (form.length >= cfg.min && !cfg.values.contains(form)) {
        cfg.values.add(form)
        changed = true
      }
    }
    if (changed) {
      cfg.values.sortByDescending { it.length }
    }
  }
}

fun cleanAdd(ctx: Context, value: Any?) {
  registerValue(cleanConfig(ctx), value)
}

// Every scalar under a sensitive name in the options, at any depth and of any
// shape: a credential mistyped as a map or a number is still one, and a
// message can quote it. A key under `feature` names a feature, not a field,
// so a feature called secrets does not make its settings secret.
// The test feature's entity data holds no credential, and nor do rbac's
// rules, keyed by entity and operation names.
internal fun registerSensitive(cfg: CleanConfig, opts: Map<String, Any?>) {
  val seen = mutableListOf<Any>()
  for ((k, v) in opts) {
    val under = sensitiveKey(cfg, k)
    when {
      "feature" == k && v is Map<*, *> -> for ((name, fopts) in v) {
        addSensitive(cfg, plainSettings(fopts, name?.toString()), under, 2, seen)
      }
      "feature" == k && v is List<*> -> for (fopts in v) {
        addSensitive(cfg, plainSettings(fopts, (fopts as? Map<*, *>)?.get("name") as? String), under, 2, seen)
      }
      else -> addSensitive(cfg, v, under, 1, seen)
    }
  }
}

// A credential by its record: every scalar it holds, whatever its key.
internal fun addSecret(cfg: CleanConfig, value: Any?) {
  addSensitive(cfg, value, true, 0, mutableListOf())
}

private fun plainSettings(block: Any?, name: String?): Any? =
  if (block is Map<*, *>) block.filterKeys { it != "entity" && !("rbac" == name && it == "rules") }
  else block

private fun addSensitive(cfg: CleanConfig, v: Any?, under: Boolean, depth: Int, seen: MutableList<Any>) {
  if (v == null || MAXDEPTH <= depth) {
    return
  }
  if (v is String || v is Number) {
    if (under) {
      for (text in listOf(v.toString(), Struct.stringify(v), wireText(v))) registerValue(cfg, text)
    }
    return
  }
  if (seen.any { it === v }) {
    return
  }
  seen.add(v)
  when (v) {
    is Map<*, *> -> for ((k, item) in v) {
      addSensitive(cfg, item, under || sensitiveKey(cfg, k), depth + 1, seen)
    }
    is Collection<*> -> for (item in v) {
      addSensitive(cfg, item, under, depth + 1, seen)
    }
    is Array<*> -> for (item in v) {
      addSensitive(cfg, item, under, depth + 1, seen)
    }
  }
}

private fun maskValue(cfg: CleanConfig, value: String): String {
  if (0 < cfg.hint && value.length > 2 * cfg.hint) {
    return cfg.mask + value.substring(value.length - cfg.hint)
  }
  return cfg.mask
}

private fun cleanString(cfg: CleanConfig, text: String): String {
  val values = synchronized(cfg) { cfg.values.toList() }
  var out = text
  for (value in values) {
    if (out.contains(value)) {
      out = out.replace(value, maskValue(cfg, value))
    }
  }
  return out
}

private fun sensitiveKey(cfg: CleanConfig, key: Any?): Boolean {
  if (key == null || key is Number) {
    return false
  }
  val nk = normkey(key)
  for (k in cfg.keys) {
    if (nk.contains(k)) {
      return true
    }
  }
  return false
}

private val DROP = Any()

private fun isfunc(v: Any): Boolean {
  if (v is Function<*>) {
    return true
  }
  val cls = v.javaClass
  return cls.isSynthetic || cls.interfaces.any { it.name.startsWith("java.util.function.") }
}

private fun stackOf(err: Throwable): String {
  val sw = StringWriter()
  err.printStackTrace(PrintWriter(sw))
  return sw.toString()
}

// The UTF-8 length a string is sent with, counted rather than encoded.
private fun utf8Length(text: String): Int {
  var n = 0
  var i = 0
  while (i < text.length) {
    val c = text[i]
    if (c.code < 0x80) {
      n += 1
    } else if (c.code < 0x800) {
      n += 2
    } else if (!c.isSurrogate()) {
      n += 3
    } else if (c.isHighSurrogate() && i + 1 < text.length && text[i + 1].isLowSurrogate()) {
      n += 4
      i++
    } else {
      // An unpaired half is sent as one replacement byte.
      n += 1
    }
    i++
  }
  return n
}

// The request body of a point the model marks binary, and a response body
// that is bytes. A string shorter than the registry accepts is not told from
// ordinary text.
private fun binaryBodies(ctx: Context?, cfg: CleanConfig): List<BinaryBody> {
  val known = { v: Any? -> v != null && (v !is String || cfg.min <= v.length) }
  val bodies = mutableListOf<BinaryBody>()

  val body = Struct.getprop(ctx?.point, "body", null)
  if ("raw" == Struct.getprop(body, "kind", null) && true == Struct.getprop(body, "binary", null)) {
    val raw = ctx?.sources?.get(Media.RAW_BODY) ?: ctx?.reqdata?.get(Media.RAW_BODY)
    bodies.add(BinaryBody(
      listOf(ctx?.spec?.body, raw, (raw as? BinarySource)?.data).filter(known).filterNotNull(),
      Struct.getprop(body, "media", null) as? String, true))
  }

  // An encoded multipart body, and a form body that carries a file.
  val kind = Struct.getprop(body, "kind", null)
  val files = (Struct.getprop(body, "fields", null) as? List<*>)
    ?.any { true == Struct.getprop(it, "binary", null) } ?: false
  if ("multipart" == kind || ("form" == kind && files)) {
    bodies.add(BinaryBody(listOf(ctx?.spec?.body).filter(known).filterNotNull(),
      Response.headerValue(ctx?.spec?.headers, "content-type").ifEmpty { null }, true))
  }

  val response = ctx?.response
  val type = Response.headerValue(response?.headers, "content-type")
  if (response != null && Response.isBinaryResponse(ctx?.point, type)) {
    bodies.add(BinaryBody(listOf(response.body, ctx?.result?.text).filter(known).filterNotNull(),
      type.ifEmpty { null }, false))
  }

  return bodies.filter { it.live.isNotEmpty() }
}

// Bytes are described, never copied (ADR-006): the kind, and the size and
// media type where they are known. A string is bytes only as a live body.
// Null for a value that is not bytes.
private fun describeBinary(v: Any, bins: List<BinaryBody>): MutableMap<String, Any?>? {
  val bin = bins.firstOrNull { it.holds(v) }
  val desc = linkedMapOf<String, Any?>()

  when (v) {
    is String -> {
      if (bin == null) {
        return null
      }
      desc[BINARY] = "bytes"
      if (bin.sized) {
        desc["size"] = utf8Length(v)
      }
    }
    is ByteArray -> {
      desc[BINARY] = "bytes"
      desc["size"] = v.size
    }
    is ByteBuffer -> {
      desc[BINARY] = "bytes"
      desc["size"] = v.remaining()
    }
    is InputStream, is Reader -> desc[BINARY] = "stream"
    else -> return null
  }

  val type = bin?.type
  if (type != null) {
    desc["type"] = type
  }
  return desc
}

// The SDK's own objects have no serialisation hook, so this is the record
// each one leaves as. The context stays raw on the error and is not here.
private fun record(v: Any): MutableMap<String, Any?> {
  val out = linkedMapOf<String, Any?>()
  when (v) {
    is Throwable -> {
      out["message"] = v.message ?: ""
      out["stack"] = stackOf(v)
      if (v is SdkError) {
        out["sdk"] = v.sdk
        out["code"] = v.code
        out["status"] = v.status
        out["result"] = v.result
        out["spec"] = v.spec
      }
    }
    is Spec -> {
      out["method"] = v.method
      out["base"] = v.base
      out["prefix"] = v.prefix
      out["suffix"] = v.suffix
      out["path"] = v.path
      out["url"] = v.url
      out["params"] = v.params
      out["query"] = v.query
      out["headers"] = v.headers
      out["body"] = v.body
      out["step"] = v.step
    }
    is Result -> {
      out["ok"] = v.ok
      out["status"] = v.status
      out["statusText"] = v.statusText
      out["headers"] = v.headers
      out["body"] = v.body
      out["text"] = v.text
      out["resdata"] = v.resdata
      out["resmatch"] = v.resmatch
      out["err"] = v.err
      out["paging"] = v.paging
    }
    is Response -> {
      out["status"] = v.status
      out["statusText"] = v.statusText
      out["headers"] = v.headers
      out["body"] = v.body
      out["err"] = v.err
    }
    is Operation -> {
      out["entity"] = v.entity
      out["name"] = v.name
      out["input"] = v.input
    }
    is Context -> {
      out["id"] = v.id
      out["op"] = v.op
      out["spec"] = v.spec
      out["entity"] = v.entity
      out["result"] = v.result
      out["response"] = v.response
      out["meta"] = v.meta
    }
    is Entity -> {
      out["name"] = v.name
      out["data"] = try { v.data() } catch (e: RuntimeException) { null }
    }
  }
  return out
}

// A masked plain-data copy: functions dropped, cycles cut, and nothing
// shared with the live value, whose spec must stay raw.
@Suppress("UNCHECKED_CAST")
private fun snapshot(
  cfg: CleanConfig, bin: List<BinaryBody>, v: Any?, key: Any?, depth: Int, seen: Seen,
): Any? {
  if (v == null || v === Struct.UNDEF) {
    return v
  }

  if (v is String) {
    if (sensitiveKey(cfg, key)) {
      return maskValue(cfg, v)
    }
    return describeBinary(v, bin) ?: cleanString(cfg, v)
  }

  if (isfunc(v)) {
    return DROP
  }

  if (v is Number || v is Boolean || v is Char) {
    return if (sensitiveKey(cfg, key)) cfg.mask else v
  }

  if (MAXDEPTH <= depth || v === Loop) {
    return CIRCULAR
  }
  if (seen.held.containsKey(v)) {
    seen.cuts++
    return CIRCULAR
  }

  if (sensitiveKey(cfg, key)) {
    return cfg.mask
  }

  if (v is BinarySourceBase) {
    return v.describe()
  }
  if (v is BodyPlan) {
    return v.describe()
  }

  val desc = describeBinary(v, bin)
  if (desc != null) {
    return desc
  }

  val cuts = seen.cuts
  seen.held[v] = true
  try {
    return when (v) {
      is List<*> -> {
        val out = mutableListOf<Any?>()
        v.forEachIndexed { i, item ->
          val s = snapshot(cfg, bin, item, i, depth + 1, seen)
          if (s !== DROP) {
            out.add(s)
          }
        }
        out
      }
      is Map<*, *> -> plain(cfg, bin, v, depth, seen)
      is Throwable, is Spec, is Result, is Response, is Operation, is Context, is Entity ->
        plain(cfg, bin, record(v), depth, seen)
      else -> cleanString(cfg, v.toString())
    }
  } finally {
    if (cuts == seen.cuts) {
      seen.held.remove(v)
    }
  }
}

private fun plain(
  cfg: CleanConfig, bin: List<BinaryBody>, v: Map<*, *>, depth: Int, seen: Seen,
): MutableMap<String, Any?> {
  val out = linkedMapOf<String, Any?>()
  for ((k, item) in v) {
    val s = snapshot(cfg, bin, item, k, depth + 1, seen)
    if (s !== DROP) {
      out[cleanName(cfg, out, k.toString())] = s
    }
  }
  return out
}

// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
private fun cleanName(cfg: CleanConfig, out: Map<String, Any?>, key: String): String {
  val name = cleanString(cfg, key)
  if (name == key || !out.containsKey(name)) {
    return name
  }
  var i = 1
  while (out.containsKey(name + "#" + i)) {
    i++
  }
  return name + "#" + i
}

// With no context there is no operation's body to name: bytes go by type alone.
internal fun cleanWith(cfg: CleanConfig, value: Any?, ctx: Context? = null): Any? {
  if (!cfg.active) {
    return value
  }

  if (value is String) {
    return cleanString(cfg, value)
  }

  val bin = binaryBodies(ctx, cfg)

  // An SdkError is cleaned in place, since it is about to be thrown.
  if (value is SdkError) {
    value.msg = cleanString(cfg, value.msg)
    value.code = cleanString(cfg, value.code)
    value.result = snapshot(cfg, bin, value.result, "result", 1, Seen())
    value.spec = snapshot(cfg, bin, value.spec, "spec", 1, Seen())
    return value
  }

  // A foreign exception's message cannot be rewritten, so it is replaced by
  // an SdkError with the cleaned message and the original frames; the
  // original is not attached, as a printed stack trace would show it.
  if (value is Throwable) {
    val out = SdkError("", cleanString(cfg, value.message ?: value.toString()), null)
    out.stackTrace = value.stackTrace
    return out
  }

  val out = snapshot(cfg, bin, value, null, 0, Seen())
  return if (out === DROP) null else out
}

fun clean(ctx: Context, value: Any?): Any? {
  return cleanWith(cleanConfig(ctx), value, ctx)
}

fun cleanKey(ctx: Context, key: Any?): Boolean {
  return sensitiveKey(cleanConfig(ctx), key)
}

// Whether a named value is a secret: by its name, or by a registered value
// it holds. Answered with clean off too: a redirect asks, not a diagnostic.
fun cleanSecret(ctx: Context?, key: Any?, value: Any?): Boolean {
  val cfg = cleanConfig(ctx)
  if (sensitiveKey(cfg, key)) {
    return true
  }
  if (value !is String) {
    return false
  }
  val values = synchronized(cfg) { cfg.values.toList() }
  return values.any { value.contains(it) }
}
