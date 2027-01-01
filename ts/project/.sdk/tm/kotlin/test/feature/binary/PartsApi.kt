package KOTLINPACKAGE.sdktest

// The API of a shared case of an upload in numbered parts: what it holds each request
// against, and what it answers where the case does not say it.

import java.net.URLDecoder
import java.net.URLEncoder
import java.time.Instant

import KOTLINPACKAGE.sdktest.CorpusCase.Got
import KOTLINPACKAGE.sdktest.CorpusCase.ORIGIN
import KOTLINPACKAGE.sdktest.CorpusCase.bytesOf
import KOTLINPACKAGE.sdktest.CorpusCase.changed
import KOTLINPACKAGE.sdktest.CorpusCase.count
import KOTLINPACKAGE.sdktest.CorpusCase.differs
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.recorded
import KOTLINPACKAGE.sdktest.CorpusCase.same
import KOTLINPACKAGE.sdktest.CorpusCase.signature
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusCase.text
import KOTLINPACKAGE.utility.Json

@Suppress("UNCHECKED_CAST")
internal abstract class PartsApi(kase: Map<String, Any?>, entity: String) : PartsUploads(kase, entity) {

  val facts: Map<String, Any?> = factsOf(entity)
  val part: Map<String, Any?> = suite.sub(facts, "part")
  val complete: Map<String, Any?> = suite.sub(facts, "complete")
  val field: String = keyOf(entity).field

  fun parts(): List<Any?> = list(member(this.kase["file"], "parts"))

  private fun wrong(what: String) = note("wire", listOf(what))

  private fun isPart(bytes: ByteArray, n: Int) {
    val of = valuesOf(n)
    if (!bytes.contentEquals(bytesOf(this.kase, mapOf("from" to of["offset"], "size" to of["size"])))) {
      wrong("its " + bytes.size + " byte(s) are not part $n")
    }
  }

  // The bytes of the file that a form has under a name.
  private fun fileIn(body: ByteArray, field: Any?): ByteArray {
    val form = String(body, Charsets.ISO_8859_1)
    val from = form.indexOf("\r\n\r\n", form.indexOf("; name=\"$field\"")) + 4
    return body.copyOfRange(from, form.indexOf("\r\n" + form.substringBefore("\r\n"), from))
  }

  override fun check(want: Map<String, Any?>, got: Got): Boolean {
    val op = want["op"].toString()
    val n = want["part"]?.let { count(it).toInt() } ?: parts().size
    if ("leg" == op) {
      note("wire", differs(mapOf("url" to got.url, "method" to got.method),
        mapOf("url" to this.url, "method" to "PUT"), "it"))
      isPart(got.body, n)
      return true
    }
    val role = if ("ask" == op) "part" else op
    val args = argsOf(role, n)
    val point = pointOf(role, args)
    val path = list(point["parts"]).map { it.toString() }.joinToString("/") { one ->
      if (!one.startsWith("{")) one
      else URLEncoder.encode(args[one.drop(1).dropLast(1)].toString(), Charsets.UTF_8).replace("+", "%20")
    }
    note("wire", differs(mapOf("method" to got.method, "url" to got.url.substringBefore("?")),
      mapOf("method" to point["method"], "url" to ORIGIN["api"].toString() + "/" + path), "it"))

    val bytes = suite.sub(this.part, "bytes")
    if ("part" == op) isPart(if ("raw" == bytes["kind"]) got.body else fileIn(got.body, bytes["field"]), n)
    val json = got.headers["content-type"].toString().startsWith("application/json")
    val body = if (json) Json.parseOrNull(String(got.body)) else null
    val query = searched(got.url.substringAfter("?", ""))
    for ((name, value) in args) {
      if ("{$name}" in list(point["parts"])) continue
      val asked = declared(point, "query", name)
      val header = declared(point, "header", name)
      val held = if (asked != null) query[wireOf(asked, name)]
        else if (header != null) got.headers[wireOf(header, name).lowercase()] else member(body, name)
      if (if ("#ANY" == value) held == null
        else !same(held, if (asked == null && header == null) value else value.toString())) {
        wrong("its $name is " + text(held) + ", not " + text(value))
      }
    }
    return false
  }

  // The endpoint that a request is for: the one that asks for the most of what it is given.
  private fun pointOf(role: String, args: Map<String, Any?>): Map<String, Any?> {
    val op = suite.sub(factsOf(this.entity), role)
      .ifEmpty { mapOf("op" to (if ("open" == role) "create" else role)) }
    return pointsOf(this.entity, op).filter { point -> asks(point).all { args[it] != null } }
      .maxByOrNull { asks(it).size } ?: mapOf()
  }

  private fun tags(n: Int): Map<String, Any?> = textsOf(this.complete["item"])
    .filter { it.startsWith("header:") }.associate { it.substring(7) to "\"tag-$n\"" }

  // What the API answers, where the case does not say it: a part with values for the
  // completion to list, which a link's bytes are answered with in part.
  override fun reply(req: Map<String, Any?>, res: Map<String, Any?>, got: Got): Map<String, Any?> {
    if (res["record"] == null && (res["status"] != null || res["body"] != null)) return res
    val op = req["op"].toString()
    if ("leg" == op) return mapOf("headers" to tags(this.asked))
    val role = if ("ask" == op) "part" else op
    val index = count(req["part"]).toInt()
    val point = pointOf(role, if ("open" == role) this.opening else argsOf(role, index))
    val headers = suite.sub(res, "headers")
    return when (role) {
      "open" -> {
        this.uploads++
        this.entries = mutableListOf()
        this.made = null
        this.record = recordOf(this.entity, this.kase, "up-" + this.uploads, res["record"])
        recorded(point, this.record, headers)
      }
      "load" -> {
        this.record = merged(this.opening, recordOf(this.entity, this.kase, this.record!![this.field], res["record"]))
        recorded(point, this.record, headers)
      }
      "complete" -> {
        val other = this.complete["entity"]
        this.made = changed(if (other == null) merged(this.record, mapOf("title" to "finished"))
          else mapOf(keyOf(other.toString()).field to "made-1", "title" to "finished"),
          res["record"] ?: mapOf<String, Any?>()) as Map<String, Any?>
        merged(res, recorded(point, this.made, headers))
      }
      "held" -> recorded(point, res["record"] ?: list(res["parts"]).mapTo(mutableListOf()) { listed(it) }, headers)
      "part" -> answered(req, point, index)
      else -> recorded(point, this.record, headers)
    }
  }

  // The API lists its parts in records of its own, with their tags bare of quotes. It
  // gives the number of each only where the completion lists nothing.
  private fun listed(n: Any?): Any? {
    val index = count(n).toInt()
    if (this.complete["list"] == null) return linkedMapOf("no" to valuesOf(index)["number"])
    val entry = this.entries[index]
    return unquoted(entry as? Map<*, *> ?: mapOf("tag" to entry))
  }

  private fun answered(req: Map<String, Any?>, point: Map<String, Any?>, index: Int): Map<String, Any?> {
    val n = ++this.asked
    val own = this.complete.isEmpty() && this.part["entity"] == null
    val record = merged(if (own) this.record else mapOf("id" to "part-$n"), mapOf("note" to "n$n"))
    val item = this.complete["item"]
    for (path in textsOf(item)) {
      if ("{" !in path && ":" !in path && "id" != path) RunnerSupport.place(record, path, "value-$n", true)
    }
    val headers = tags(n)
    val values = valuesOf(index)
    val at = { path: Any? ->
      val told = path.toString()
      if (told.startsWith("header:")) headers[told.substring(7)] else valueOf(told, values, record)
    }
    while (this.entries.size <= index) this.entries.add(null)
    this.entries[index] = when (item) {
      null -> merged(record)
      is String -> at(item)
      else -> merged(item).apply { replaceAll { _, path -> at(path) } }
    }
    if (own) this.made = record
    if ("ask" == req["op"]) {
      this.url = ORIGIN["far"].toString() + "/parts/$n?sig=" + signature(n)
      linked(this.entity, record, point["links"], this.url)
    }
    return recorded(point, record, headers)
  }

  companion object {
    fun asks(point: Map<String, Any?>): List<Any?> = list(suite.sub(point, "select")["exist"])

    private fun declared(point: Map<String, Any?>, kind: String, name: String): Any? =
      list(suite.sub(point, "args")[kind]).firstOrNull { name == member(it, "name") }

    fun wireOf(arg: Any?, name: String): String = (member(arg, "orig") ?: name).toString()

    fun searched(query: String): Map<String, String> =
      query.split("&").filter { it.isNotEmpty() }.reversed().associate { pair ->
        URLDecoder.decode(pair.substringBefore("="), Charsets.UTF_8) to
          URLDecoder.decode(pair.substringAfter("=", ""), Charsets.UTF_8)
      }

    fun unquoted(node: Any?): Any? = when (node) {
      is Map<*, *> -> merged(node).apply { replaceAll { _, value -> unquoted(value) } }
      is String -> node.replace("\"", "")
      else -> node
    }

    // States a link for a part's bytes where the model says that a record has it.
    fun linked(entity: String, record: MutableMap<String, Any?>, links: Any?, url: String) {
      val slot = member(suite.sub(factsOf(entity), "part")["bytes"], "slot")
      val link = list(links).first { "write" == member(it, "dir") && slot == member(it, "slot") }
      RunnerSupport.place(record, member(link, "url").toString(), url, true)
      member(link, "expires")?.let {
        RunnerSupport.place(record, it.toString(), Instant.now().plusSeconds(3600).toString(), true)
      }
    }
  }
}
