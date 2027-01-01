package KOTLINPACKAGE.sdktest

// The uploads in numbered parts that this SDK has, and what a case's requests hold by
// its model.

import java.lang.reflect.Method

import KOTLINPACKAGE.sdktest.CorpusCase.ORIGIN
import KOTLINPACKAGE.sdktest.CorpusCase.changed
import KOTLINPACKAGE.sdktest.CorpusCase.count
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusCase.text

private val ROLES = listOf("part", "complete", "abort", "held")

private val BRACES = Regex("\\{([\\w:]+)\\}")

private val LONE = Regex("\\{(\\w+)\\}")

private val HASHED = Regex("\\{(md5|sha\\d+)")

@Suppress("UNCHECKED_CAST")
internal abstract class PartsUploads(kase: Map<String, Any?>, val entity: String) : CorpusSupport(kase) {

  class Key(val name: String, val field: String)

  // What opens the upload, and how many the API has opened.
  val opening: Map<String, Any?> = openingOf(entity, kase)
  var uploads = 0

  // The API's record of each by its key, and of the one that the entity stands for.
  val records = linkedMapOf<String, Map<String, Any?>?>()
  var record: Map<String, Any?>? = null

  // What a completion is to list of each part that the API was sent.
  var entries = mutableListOf<Any?>()

  // How many parts were asked for, and the link of the last.
  var asked = 0
  var url = ""

  // What the upload's entity held before a send, and what it is to hold, or answer, after it.
  var before: Any? = null
  var made: Map<String, Any?>? = null

  init {
    this.open = bodyHashed() && "form" == kindOf(entity)["bytes"]
  }

  // What the braces stand for in the nth part, or in the whole file after the last.
  fun valuesOf(n: Int): Map<String, Any?> {
    val file = suite.sub(this.kase, "file")
    val parts = list(file["parts"]).map { count(it) }
    val one = n < parts.size
    val from = if (one) parts.take(n).sum() else 0
    val size = if (one) parts[n] else count(file["size"])
    return mapOf("number" to first(this.entity) + n, "offset" to from, "size" to size,
      "range" to "bytes $from-" + (from + size - 1) + "/" + file["size"]) +
      suite.sub(file, "hash").mapValues { member(it.value, n.toString()) }
  }

  // What a request is to give its endpoint, by the model's names.
  fun argsOf(role: String, n: Int): Map<String, Any?> {
    val op = suite.sub(factsOf(this.entity), role)
    val values = valuesOf(n)
    val out = linkedMapOf<String, Any?>()
    val names = if ("open" == role) this.opening.keys else (op["args"]?.let { list(it) }
      ?: argumentsFor(this.entity, role))
    for (name in names) out[name.toString()] = this.opening[name]
    for ((name, text) in suite.sub(op, "fields")) {
      val value = valueOf(text.toString(), values, this.record) ?: continue
      out[name] = if (name in list(op["text"])) value.toString() else value
    }
    if (op["entity"] == null && "open" != role) {
      out[keyOf(this.entity).name] = member(this.record, keyOf(this.entity).field)
    }
    if ("complete" == role && op["list"] != null) {
      out[op["list"].toString()] = this.entries.take(list(member(this.kase["file"], "parts")).size)
    }
    return out.filterValues { it != null }
  }

  companion object {
    val ACCESSOR: Map<String, Method> by lazy { suite.accessors() }

    // Whether the API's own signature holds a hash of the body, which a form has none of.
    fun bodyHashed(): Boolean {
      val signer = suite.sub(list(suite.config()["schemes"]).firstOrNull(), "hmac")
      return listOf("sign", "value").any { "bodyhash" in text(signer[it]) }
    }

    fun modelOf(entity: String): Map<String, Any?> =
      suite.sub(suite.sub(suite.config(), "entity"), entity)

    fun factsOf(entity: String): Map<String, Any?> = suite.sub(modelOf(entity), "session")

    fun textsOf(item: Any?): List<String> =
      if (item is String) listOf(item) else merged(item).values.map { it.toString() }

    fun inside(from: Any?, path: String): Any? = path.split(".").fold(from) { at, name -> member(at, name) }

    private fun partSize(kase: Map<String, Any?>): Long {
      val file = suite.sub(kase, "file")
      return count(file["part"] ?: list(file["parts"])[0])
    }

    private fun argumentsOf(point: Map<String, Any?>): List<Any?> =
      listOf("params", "query", "header", "cookie").flatMap { list(suite.sub(point, "args")[it]) }

    // The names of what a load is to be given, which the model's facts leave out.
    fun argumentsFor(entity: String, role: String): List<Any?> =
      if ("load" != role) listOf()
      else pointsOf(entity, mapOf("op" to role)).flatMap { argumentsOf(it) }.map { member(it, "name") }

    fun keyOf(entity: String): Key {
      val id = suite.sub(modelOf(entity), "id")
      val name = (id["name"] ?: "id").toString()
      return Key(name, (id["field"] ?: name).toString())
    }

    private fun operations(entity: String): List<Map<String, Any?>> =
      ROLES.map { suite.sub(factsOf(entity), it) }.filter { it.isNotEmpty() }

    fun pointsOf(own: String, op: Map<String, Any?>): List<Map<String, Any?>> =
      suite.points((op["entity"] ?: own).toString(), op["op"].toString())
        .filter { suite.slotName(it) == (op["action"] ?: "") }

    fun kindOf(entity: String): Map<String, Any?> {
      val facts = factsOf(entity)
      val part = suite.sub(facts, "part")
      val complete = suite.sub(facts, "complete")
      val bytes = member(part["bytes"], "kind")
      val stated = listOf(part["fields"], complete["item"], complete["fields"]).flatMap { textsOf(it) }.joinToString(",")
      return mapOf("bytes" to bytes, "reads" to ("load" == part["op"]), "loads" to (true == facts["loads"]),
        "apart" to (part["entity"] != null || part["op"] !in listOf("create", "load")),
        "complete" to complete.isNotEmpty(), "made" to (complete["entity"] != null),
        "list" to (complete["list"] != null), "held" to (facts["held"] != null),
        "abort" to (facts["abort"] != null), "ranged" to ("{range}" in stated),
        "plugins" to listOfNotNull(if (HASHED.containsMatchIn(stated)) "digest" else null,
          if ("link" == bytes) "indirect" else null))
    }

    // What the words of a case stand for, beside a signature.
    fun wordOf(entity: String, word: String, n: Int): String? {
      val facts = factsOf(entity)
      val part = suite.sub(facts, "part")
      val complete = suite.sub(facts, "complete")
      return when (word) {
        "API", "FAR" -> ORIGIN[word.lowercase()]
        "NO" -> first(entity) + n
        "MADE" -> complete["entity"] ?: entity
        "PARTOP" -> opKey(entity, part)
        "WRITEOP" -> opKey(entity, if ("load" == part["op"]) part + ("op" to "update") else part)
        "ENDOP" -> opKey(entity, complete.ifEmpty { mapOf("op" to "create") })
        "OPENOP" -> opKey(entity, mapOf("op" to "create"))
        "LOADOP" -> opKey(entity, mapOf("op" to "load"))
        "GIVEUP" -> member(facts["abort"], "op")
        "GIVEACT" -> member(facts["abort"], "action") ?: ""
        "KEY" -> keyOf(entity).name
        "FIELD" -> keyOf(entity).field
        else -> null
      }?.toString()
    }

    private fun opKey(entity: String, op: Map<String, Any?>): String =
      (op["entity"] ?: entity).toString() + "." + op["op"] + (op["action"]?.let { ":$it" } ?: "")

    fun first(entity: String): Long = member(factsOf(entity)["part"], "first")?.let { count(it) } ?: 1

    // What opens an upload: what its endpoint needs, the size of its parts where the API
    // says that, and what of this body another operation requires as well.
    fun openingOf(entity: String, kase: Map<String, Any?>): Map<String, Any?> {
      val ops = operations(entity)
      val declared = ops.flatMap { pointsOf(entity, it) }.flatMap { argumentsOf(it) }.map { member(it, "name") }
      val opening = suite.params(pointsOf(entity, mapOf("op" to "create"))[0])
      for (name in ops.flatMap { list(it["args"]) }) {
        if (name !in declared) opening[name.toString()] = "$name-1"
      }
      sized(entity, kase, opening)
      return opening
    }

    private fun sized(entity: String, kase: Map<String, Any?>, record: MutableMap<String, Any?>) {
      val part = member(factsOf(entity)["size"], "part")
      if (part is String) RunnerSupport.place(record, part, partSize(kase), true)
    }

    fun recordOf(entity: String, kase: Map<String, Any?>, id: Any?, given: Any?): Map<String, Any?> {
      val record = linkedMapOf<String, Any?>()
      for (path in operations(entity).flatMap { textsOf(it["fields"]) }.filter { "{" !in it }) {
        RunnerSupport.place(record, path, "$id-" + path.replace(Regex("\\W"), "-"), true)
      }
      sized(entity, kase, record)
      return merged(record, mapOf(keyOf(entity).field to id), given)
    }

    // What a text of the model stands for: a value alone in braces keeps its type, and a
    // text without braces is a path.
    fun valueOf(text: String, values: Map<String, Any?>, from: Any?): Any? {
      if ("{" !in text) return inside(from, text)
      val lone = LONE.matchEntire(text)
      val value = if (lone != null) values[lone.groupValues[1]]
      else BRACES.replace(text) { (values[it.groupValues[1]] ?: "#ANY").toString() }
      return if (value == null || "#ANY" in value.toString()) "#ANY" else value
    }

    // Runs with the facts of a case. An operation takes each value whose name begins with `x-`,
    // which only a case gives it, in a header, and there each of the case's own arguments too.
    fun stating(entity: String, kase: Map<String, Any?>, run: () -> Unit) {
      val session = factsOf(entity)
      val key = keyOf(entity)
      val field = kase["key"] ?: key.field
      val facts = merged(mapOf("slot" to mapOf("action" to "whole")), changed(session, kase["session"] ?: mapOf<String, Any?>()))
      facts["size"] = if (kase.containsKey("size")) kase["size"]
        else if (member(session["size"], "part") is String) session["size"] else mapOf("part" to partSize(kase))
      if (suite.sub(kase, "session").containsKey("slot")) facts.remove("slot")
      val undo = mutableListOf<() -> Unit>()
      for (role in listOf("open", "load") + ROLES) {
        val op = suite.sub(facts, role)
        val fields = suite.sub(op, "fields")
        val added = suite.sub(kase, "args").mapValues { member(it.value, role) }.filterValues { it != null }
        val headers = fields.keys.filter { it.startsWith("x-") }.associateWith<String, Any?> { false } + added
        // The model names the key of the record, which a case can spell otherwise.
        if (op.isNotEmpty()) {
          facts[role] = op + mapOf("fields" to fields.mapValues { if (key.field == it.value) field else it.value },
            "args" to list(op["args"]) + added.keys)
        }
        val of = op.ifEmpty { mapOf("op" to (if ("open" == role) "create" else role)) }
        for (point in pointsOf(entity, of)) {
          val args = suite.sub(point, "args")
          stated(undo, point, "args", args + ("header" to list(args["header"]) + headers.map { (name, reqd) ->
            mapOf("name" to name, "orig" to name, "type" to "`\$STRING`", "kind" to "header", "reqd" to reqd)
          }))
        }
      }
      stated(undo, modelOf(entity), "session", facts)
      stated(undo, modelOf(entity), "id", mapOf("name" to key.name, "field" to field))
      try {
        run()
      } finally {
        undo.asReversed().forEach { it() }
      }
    }

    private fun stated(undo: MutableList<() -> Unit>, at: Map<String, Any?>, name: String, value: Any?) {
      val node = at as MutableMap<String, Any?>
      val was = LinkedHashMap(node)
      undo.add {
        node[name] = was[name]
        node.keys.retainAll(was.keys)
      }
      node[name] = value
    }

    fun uploadsFor(kase: Map<String, Any?>): List<String> =
      ACCESSOR.keys.filter { "parts" == factsOf(it)["dialect"] }.sorted().filter { entity ->
        val kind = kindOf(entity)
        list(kind["plugins"]).all { suite.has(it.toString()) } && suite.sub(kase, "upload").all { (name, want) ->
          if (want is List<*>) kind[name] in want else kind[name] == want
        }
      }
  }
}
