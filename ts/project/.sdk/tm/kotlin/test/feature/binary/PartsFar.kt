package KOTLINPACKAGE.sdktest

// The far ends of a file that goes in numbered parts: the API of the uploads of one entity,
// by the facts that a case states for it, and the storage that their links lead to. Each
// request is held against what the model gives it.

import java.io.ByteArrayOutputStream
import java.net.URLDecoder
import java.security.MessageDigest
import java.util.Base64
import java.util.Collections
import java.util.HexFormat
import java.util.TreeMap

import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.same
import KOTLINPACKAGE.sdktest.CorpusCase.signature
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusCase.text
import KOTLINPACKAGE.sdktest.LinkFar.Companion.say
import KOTLINPACKAGE.sdktest.LinkFar.Companion.sha256
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.argumentsFor
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.factsOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.first
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.keyOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.pointsOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.recordOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.textsOf
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.valueOf
import KOTLINPACKAGE.utility.Json

// The largest file that the API keeps, beside its length and its digest.
private const val KEPT = 100000

private val JSON = mapOf("content-type" to "application/json")

private val HASHES = mapOf("md5" to "MD5", "sha1" to "SHA-1", "sha256" to "SHA-256", "sha512" to "SHA-512")

private val NAME = Regex("; name=\"([^\"]*)\"", RegexOption.IGNORE_CASE)
private val FILENAME = Regex("; filename=\"([^\"]*)\"", RegexOption.IGNORE_CASE)
private val TYPE = Regex("^content-type: *(\\S+)", setOf(RegexOption.IGNORE_CASE, RegexOption.MULTILINE))

// No run of these bytes comes twice, so a part says itself where it stands.
private val TAPE = (0 until 90).fold(ByteArray(0)) { out, n -> out + sha256().digest("block $n".toByteArray()) }
  .copyOf(PartsFar.SIZE)

/** What a case has the ends do in place of the usual answer. */
internal typealias Own = (Answer) -> Answer

internal class PartsFar(private val site: PartsSite) {

  /** A part as it came: where in its file it is, and what a completion is to list of it. */
  class Piece(val offset: Long, val size: Long, val data: ByteArray, val entry: Any?)

  /** An upload that the API has opened, with each part as often as it came. */
  class Upload(val id: String, val record: Map<String, Any?>) {
    private val came = mutableListOf<Piece>()
    private val hash = sha256()
    private var total = 0L

    @Volatile var gone = false

    // The last version of each part, in the order of the file.
    @Synchronized
    fun pieces(): List<Piece> = this.came.associateByTo(TreeMap<Long, Piece>()) { it.offset }.values.toList()

    fun sizes(): List<Long> = pieces().map { it.size }

    fun size(): Long = sizes().sum()

    fun file(): ByteArray = pieces().fold(ByteArray(0)) { out, piece -> out + piece.data }

    // What came in all, as it came.
    @Synchronized
    fun sum(): String = this.total.toString() + " " + HexFormat.of().formatHex(this.hash.digest())

    @Synchronized
    fun takes(bytes: ByteArray) {
      this.hash.update(bytes)
      this.total += bytes.size
      LinkFar.passed(this.total - bytes.size, this.total)
    }

    @Synchronized
    fun put(piece: Piece) {
      this.came.add(piece)
    }

    @Synchronized
    fun lose(offset: Long) {
      this.came.removeIf { offset == it.offset }
    }
  }

  /** The operation that a request is of, with what it is given by the model's names. */
  private class Meant(val role: String, val op: Map<String, Any?>, val point: Map<String, Any?>,
    val args: Map<String, Any?>)

  /** What a link is for: an upload, what it was asked for with, and the record it came in. */
  private class Lead(val upload: Upload, val args: Map<String, Any?>, val record: Map<String, Any?>)

  /** The bytes of a part: how many, those of a small file, and what each hash makes of them. */
  private class Came(val size: Long, val data: ByteArray, val hashes: Map<String, Any?>)

  private val uploads = mutableListOf<Upload>()
  private val leads = mutableMapOf<String, Lead>()
  private var parts = 0

  // What came since the plan, and what it has the ends do with the nth request of a kind.
  private val all = mutableListOf<LinkFar.Req>()
  private val rules = mutableMapOf<String, MutableMap<Int, Own>>()

  // The name and the type of each file in a form.
  private val names = mutableListOf<List<String?>>()

  @Synchronized
  fun plan() {
    this.all.clear()
    this.rules.clear()
    this.names.clear()
  }

  // What is done with the nth request of a kind in place of the usual.
  @Synchronized
  fun rule(role: String, nth: Int, own: Own) {
    this.rules.getOrPut(role) { mutableMapOf() }[nth] = own
  }

  // The API loses a part of its last upload before it answers.
  fun dropping(index: Int): Own = { usual ->
    { req ->
      last().lose(index * this.site.part)
      usual(req)
    }
  }

  @Synchronized
  fun uploads(): List<Upload> = this.uploads.toList()

  fun last(): Upload = uploads().last()

  // The requests so far, but for those that ask for a link.
  @Synchronized
  fun requests(): List<LinkFar.Req> = this.all.filter { "ask" != it.role }

  @Synchronized
  fun names(): List<List<String?>> = this.names.toList()

  // Counts a request of a kind, which the case may answer or end.
  private fun ruled(req: LinkFar.Req, role: String, usual: Answer) {
    val own = synchronized(this) {
      req.role = role
      this.all.add(req)
      this.rules[role]?.get(this.all.count { role == it.role })
    }
    (if (own == null) usual else own(usual))(req)
  }

  // The API: a part, or the link that its bytes are to go to, and what is beside the parts.
  fun hand(req: LinkFar.Req) {
    val meant = meant(req, members(req))
    if (meant == null) {
      this.site.far.wrong(req.method + " " + req.url + " is no request of this upload's")
      return say(404)(req)
    }
    val asks = "part" == meant.role && "link" == this.site.kind()["bytes"]
    ruled(req, if (asks) "ask" else meant.role) { taken(it, meant) }
  }

  // The storage, which takes the bytes of a part at the link that it was asked for.
  fun store(req: LinkFar.Req) {
    val lead = synchronized(this) { this.leads[req.url] }
    if (lead == null) {
      this.site.far.wrong("no link leads to " + req.url)
      return say(404)(req)
    }
    ruled(req, "part") {
      it.reply(200, keep(lead.upload, lead.args, came(it, lead.upload, null), lead.record), ByteArray(0))
    }
  }

  // What a request has in a form or as JSON, by name.
  private fun members(req: LinkFar.Req): Map<String, Any?> {
    val media = req.headers["content-type"] ?: ""
    val json = media.startsWith("application/json")
    if (!json && !media.startsWith("multipart/")) return mapOf()
    req.read()
    if (json) return merged(Json.parseOrNull(String(req.body)))
    val mark = "--" + media.substringAfter("boundary=").substringBefore(";").replace("\"", "")
    val out = linkedMapOf<String, Any?>()
    for (part in req.text().split(mark).drop(1).dropLast(1)) {
      val head = part.substringBefore("\r\n\r\n")
      NAME.find(head)?.let { out[it.groupValues[1]] = part.substringAfter("\r\n\r\n").dropLast(2) }
      FILENAME.find(head)?.let {
        synchronized(this) { this.names.add(listOf(it.groupValues[1], TYPE.find(head)?.groupValues?.get(1))) }
      }
    }
    return out
  }

  // The operation that a request is of: the one whose endpoint asks for the most of what it
  // is given, and that of a part before the plain load that it can share one with.
  private fun meant(req: LinkFar.Req, sent: Map<String, Any?>): Meant? {
    var found: Meant? = null
    var most = -1
    for (role in listOf("part", "complete", "abort", "held", "open", "load")) {
      var op = suite.sub(factsOf(this.site.entity), role)
      if (op.isEmpty() && role in listOf("open", "load")) op = mapOf("op" to if ("open" == role) "create" else role)
      for (point in if (op.isEmpty()) listOf() else pointsOf(this.site.entity, op)) {
        val args = given(point, req, sent) ?: continue
        val asks = PartsApi.asks(point)
        if (most < asks.size && asks.all { args[it] != null }) {
          found = Meant(role, op, point, args)
          most = asks.size
        }
      }
    }
    return found
  }

  // What a request gives an endpoint, or null where it is another's.
  private fun given(point: Map<String, Any?>, req: LinkFar.Req, sent: Map<String, Any?>): Map<String, Any?>? {
    val path = req.url.substringBefore("?").drop(1).split("/")
    val parts = list(point["parts"]).map { it.toString() }
    if (req.method != point["method"] || path.size != parts.size) return null
    val out = merged(sent)
    for ((part, one) in parts.zip(path)) {
      val has = URLDecoder.decode(one.replace("+", "%2B"), Charsets.UTF_8)
      if (part.startsWith("{")) out[part.drop(1).dropLast(1)] = has else if (part != has) return null
    }
    val query = PartsApi.searched(req.url.substringAfter("?", ""))
    for (kind in listOf("query", "header")) {
      for (arg in list(suite.sub(point, "args")[kind])) {
        val name = member(arg, "name").toString()
        val wire = PartsApi.wireOf(arg, name)
        (if ("query" == kind) query[wire] else req.headers[wire.lowercase()])?.let { out[name] = it }
      }
    }
    return out
  }

  private fun shown(value: Any?): String =
    if (value is Number && value.toLong().toDouble() == value.toDouble()) value.toLong().toString()
    else (value ?: "").toString()

  private fun agrees(name: String, role: String, args: Map<String, Any?>, want: Any?) {
    if (shown(want) != shown(args[name])) {
      this.site.far.wrong("the $name of a $role is " + text(args[name]) + ", not " + text(want))
    }
  }

  // Holds what the model's braces stand for in an operation against what it was given.
  private fun stands(role: String, op: Map<String, Any?>, args: Map<String, Any?>, values: Map<String, Any?>) {
    for ((name, text) in suite.sub(op, "fields")) {
      if ("{" in text.toString()) agrees(name, role, args, valueOf(text.toString(), values, null))
    }
  }

  private fun says(req: LinkFar.Req, meant: Meant, record: Any?, headers: Map<String, Any?> = mapOf()) =
    LinkSite.said(req, meant.point, record, headers)

  // An open upload is named by a value that begins with its key.
  @Synchronized
  private fun named(args: Map<String, Any?>): Upload? = this.uploads.firstOrNull { one ->
    !one.gone && args.values.any { one.id == it || it.toString().startsWith(one.id + "-") }
  }

  private fun taken(req: LinkFar.Req, meant: Meant) {
    val role = meant.role
    if ("open" == role) return says(req, meant, merged(opened().record, this.site.tells[role]))
    val upload = named(meant.args) ?: return req.reply(404, JSON, "{\"reason\":\"no such upload\"}".toByteArray())
    val opening = this.site.opening
    for (name in meant.op["args"]?.let { list(it) } ?: argumentsFor(this.site.entity, role)) {
      opening[name]?.let { agrees(name.toString(), role, meant.args, it) }
    }
    when (role) {
      "part" -> part(req, meant, upload)
      "complete" -> complete(req, meant, upload)
      "held" -> says(req, meant, listed(upload))
      // The record has what opened the upload, but not what the path says already.
      "load" -> says(req, meant, merged(opening.filterKeys { "{$it}" !in list(meant.point["parts"]) },
        upload.record, this.site.tells[role]))
      else -> {
        upload.gone = true
        says(req, meant, upload.record)
      }
    }
  }

  @Synchronized
  private fun opened(): Upload {
    val id = "up-" + (1 + this.uploads.size)
    val record = recordOf(this.site.entity, mapOf("file" to mapOf("part" to this.site.part)), id, null)
    return Upload(id, record).also { this.uploads.add(it) }
  }

  private fun part(req: LinkFar.Req, meant: Meant, upload: Upload) {
    val n = synchronized(this) { ++this.parts }
    val kind = this.site.kind()
    val own = false == kind["complete"] && false == kind["apart"]
    val record = merged(if (own) upload.record else mapOf("id" to "part-$n"), this.site.more)
    for (path in textsOf(suite.sub(this.site.facts(), "complete")["item"])) {
      if ("id" != path && "{" !in path && ":" !in path) RunnerSupport.place(record, path, "value-$n", true)
    }
    if ("link" == kind["bytes"]) {
      val to = "/parts/$n?sig=" + signature(n)
      synchronized(this) { this.leads[to] = Lead(upload, meant.args, merged(record)) }
      PartsApi.linked(this.site.entity, record, meant.point["links"], this.site.far.far + to)
      return says(req, meant, record)
    }
    val form = if ("raw" == kind["bytes"]) null else meant.args[suite.sub(meant.op, "bytes")["field"]]
    says(req, meant, record, keep(upload, meant.args, came(req, upload, form), record))
  }

  // Those that a form has come as its text.
  private fun came(req: LinkFar.Req, upload: Upload, form: Any?): Came {
    val hashes = hashes()
    val kept = ByteArrayOutputStream()
    var size = 0L
    val take = { piece: ByteArray ->
      size += piece.size
      hashes.values.forEach { it.update(piece) }
      upload.takes(piece)
      if (this.site.size <= KEPT) kept.write(piece)
    }
    if (form == null) req.read(take) else take(form.toString().toByteArray(Charsets.ISO_8859_1))
    return Came(size, kept.toByteArray(), hashed(hashes))
  }

  private fun hashes(): Map<String, MessageDigest> = HASHES.mapValues { MessageDigest.getInstance(it.value) }

  // What the braces of each hash stand for, in both of its forms.
  private fun hashed(hashes: Map<String, MessageDigest>): Map<String, Any?> = hashes.flatMap { (name, hash) ->
    val bytes = hash.digest()
    listOf(name to Base64.getEncoder().encodeToString(bytes), "$name:hex" to HexFormat.of().formatHex(bytes))
  }.toMap()

  // Holds what a request states of its bytes against them. Gives the headers that the
  // completion is to list.
  private fun keep(upload: Upload, args: Map<String, Any?>, came: Came, record: Map<String, Any?>):
    Map<String, Any?> {
    val facts = this.site.facts()
    val item = suite.sub(facts, "complete")["item"]
    val offset = if (this.site.size <= KEPT && 0 < came.size)
      Collections.indexOfSubList(TAPE.toList(), came.data.toList()).toLong() else upload.size()
    if (offset < 0) {
      this.site.far.wrong(came.size.toString() + " bytes of a part are none of the file's")
      return mapOf()
    }
    val number = first(this.site.entity) + offset / this.site.part
    val values = mapOf("number" to number, "offset" to offset, "size" to came.size,
      "range" to "bytes $offset-" + (offset + came.size - 1) + "/" + this.site.size) + came.hashes
    stands("part", suite.sub(facts, "part"), args, values)
    val tags = textsOf(item).filter { it.startsWith("header:") }.associate { it.substring(7) to "\"tag-$number\"" }
    val told = { path: Any? ->
      val of = path.toString()
      if (of.startsWith("header:")) tags[of.substring(7)] else valueOf(of, values, record)
    }
    upload.put(Piece(offset, came.size, came.data, when (item) {
      null -> record
      is String -> told(item)
      else -> merged(item).mapValues { told(it.value) }
    }))
    return tags
  }

  // The API lists its parts in records of its own, with their tags bare of quotes, and
  // without what is null. It gives the number of each only where no completion lists them.
  private fun listed(upload: Upload): List<Any?> = upload.pieces().map { piece ->
    val entry = if (!this.site.does("list")) mapOf("no" to first(this.site.entity) + piece.offset / this.site.part)
      else piece.entry as? Map<*, *> ?: mapOf("tag" to piece.entry)
    PartsApi.unquoted(entry.filterValues { it != null })
  }

  private fun complete(req: LinkFar.Req, meant: Meant, upload: Upload) {
    val op = meant.op
    if (upload.size() != this.site.size ||
      op["list"] != null && !same(upload.pieces().map { it.entry }, meant.args[op["list"]])) {
      return req.reply(400, JSON, "{\"reason\":\"not every part is here\"}".toByteArray())
    }
    if (this.site.size <= KEPT) {
      val hashes = hashes().onEach { it.value.update(upload.file()) }
      stands("complete", op, meant.args, mapOf("size" to this.site.size) + hashed(hashes))
    }
    val entity = op["entity"]?.toString()
    says(req, meant, merged(if (entity == null) upload.record
      else mapOf(keyOf(entity).field to "made-" + upload.id), mapOf("title" to "finished")))
  }

  companion object {
    const val SIZE = 2600

    // The answer to a request that was taken is lost, late, or cut short.
    val LOST: Ends = { _, _, _, _ -> }
    val LATE: Ends = { req, _, _, _ -> req.hold() }
    val SHORT: Ends = { req, status, headers, body ->
      req.begin(status, headers + ("content-length" to body.size + 10))
      req.send(body)
    }

    fun tape(size: Number = SIZE): ByteArray = TAPE.copyOf(size.toInt())

    fun ending(how: Ends): Own = { usual ->
      { req ->
        req.ends = how
        usual(req)
      }
    }
  }
}
