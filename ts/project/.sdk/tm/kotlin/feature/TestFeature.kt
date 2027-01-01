package KOTLINPACKAGE.feature

import java.io.ByteArrayOutputStream
import java.net.URI
import java.net.URLDecoder
import java.util.HexFormat
import java.util.concurrent.ThreadLocalRandom
import java.util.function.Supplier

import KOTLINPACKAGE.core.BinaryMock
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Operation
import KOTLINPACKAGE.core.ParamDef
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.bodyForm
import KOTLINPACKAGE.utility.paramValue
import KOTLINPACKAGE.utility.sentForm
import KOTLINPACKAGE.utility.struct.Struct
import KOTLINPACKAGE.utility.wireText

// Where the links that the mock hands out point, and how long one lasts.
private const val LINK_ORIGIN = "https://files.test.invalid"
private const val LINK_LASTS = 3600000L

private const val BYTES = "application/octet-stream"

private val LASTING = Regex("(?:in|seconds|ttl)$", RegexOption.IGNORE_CASE)
private val NUMERIC = Regex("NUMBER|INTEGER")

/**
 * In-memory mock transport for offline testing. Serves entity fixtures
 * (options.entity) through the normal pipeline, and optionally simulates
 * network conditions via the `net` block — mirroring the ts test feature.
 */
@Suppress("UNCHECKED_CAST")
class TestFeature : BaseFeature("test", "0.0.1", true), BinaryMock {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null
  // Requests at once share the records and the call count, under the lock.
  private val lock = Any()
  private var netcalls = 0

  // A slot's bytes, beside the record store and never in it.
  private class StoredSlot(val data: ByteArray, val type: String, var digest: String?) {
    var etag: String? = null
    // Seeded with no type: answered as the type its operation declares.
    var untyped = false
  }

  private val bytes = java.util.concurrent.ConcurrentHashMap<String, StoredSlot>()

  // An upload session's bytes as they come in, until the slot has the file.
  private class HeldUpload {
    val data = ByteArrayOutputStream()
    var size = 0L
    var complete = false
  }

  // By URL. Null where the session was ended.
  private val uploads = HashMap<String, HeldUpload?>()
  override val parts: MutableMap<String, MutableList<MutableMap<String, Any?>>?> = HashMap()
  private val secret = mintId()
  private var entities: MutableMap<String, Any?> = linkedMapOf()

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options
    this.bytes.clear()
    this.uploads.clear()
    this.parts.clear()
    seedSlots(Struct.getprop(options, "binary"))

    val entity = Helpers.toMapAny(Struct.getprop(options, "entity"))

    this.client!!.mode = "test"

    // Ensure entity ids are correct.
    Struct.walk(
      entity,
      Struct.WalkApply { key, value, _, path ->
        if (path.size == 2 && value is MutableMap<*, *> && key != null) {
          val rec = value as MutableMap<String, Any?>
          rec["id"] = key
          val declared = declaredIdField(ctx.config, path[0])
          for (idField in ownIdFields(ctx.config, path[0])) {
            // A seed that says what its route's parameter holds keeps it.
            if (idField == declared || rec[idField] == null) {
              rec[idField] = key
            }
          }
        }
        value
      },
    )

    // The records are the feature's own copy: every request deep-copies the
    // client's options, from whatever thread makes it, so nothing may change
    // them after construction.
    val entities: MutableMap<String, Any?> = Helpers.toMapAny(Struct.clone(entity)) ?: linkedMapOf()
    this.entities = entities

    val testFetcher: FetcherFn = { fctx, fullurl, fetchdef ->
      val out = synchronized(this.lock) {
        serve(fctx, entities, fullurl, fetchdef, null)
      }
      if (out != null) {
        out
      } else {
        // A body is read only for a record that is there, and outside the lock,
        // as its source can make a request of its own; the answer then looks
        // the record up again.
        val body = bodyBytes(fetchdef?.get("body"))
        synchronized(this.lock) {
          serve(fctx, entities, fullurl, fetchdef, body)
        }
      }
    }

    // Optional network behaviour simulation over the mock transport.
    val net = Helpers.toMapAny(Struct.getprop(options, "net"))
    if (net == null) {
      ctx.utility!!.fetcher = testFetcher
    } else {
      ctx.utility!!.fetcher = makeNetsim(net, testFetcher)
    }
  }

  // The entity's declared identity field (`entity.id.field`), where it names
  // one other than the `id` every record already carries.
  private fun declaredIdField(config: Any?, entityName: String): String? {
    val field = Struct.getpath(config, listOf("entity", entityName, "id", "field"))
    return if (field is String && field != "" && field != "id") field else null
  }

  // The keys besides `id` a record is found by: declared field, then route
  // parameter.
  private fun ownIdFields(config: Any?, entityName: String): List<String> =
    listOf(declaredIdField(config, entityName), routeIdField(config, entityName))
      .filterNotNull().filter { "id" != it }.distinct()

  private fun pointParts(point: Any?): List<Any?> =
    Struct.getprop(point, "parts", null) as? List<Any?> ?: listOf()

  private fun terminalParam(point: Any?): Boolean =
    (pointParts(point).lastOrNull() as? String)?.startsWith("{") ?: false

  // The names of a route's path parameters, in order.
  private fun pathParams(point: Any?): List<String> =
    pointParts(point).mapNotNull {
      Regex("^\\{([^{}/]+)\\}$").matchEntire(it.toString())?.groupValues?.get(1)
    }

  private fun actionOf(point: Any?): Any? =
    Struct.getprop(Struct.getprop(point, "select", null), "\$action", null)

  // The entity's own endpoint, not a cross-reference from another resource
  // that also returns it, by the rule makePoint falls back to: one that no
  // action names, then a terminal `{id}`, which marks a record route, then the
  // shallower path.
  private fun ownPoint(points: List<Any?>): Any? =
    points.filter { null == actionOf(it) }.ifEmpty { points }
      .minWithOrNull(compareBy({ !terminalParam(it) }, { pointParts(it).size }))

  // The parameter the entity's own route ends in, else the one query parameter
  // it requires. A route that ends in a literal gives its last parameter, where
  // no operation has a better answer.
  private fun routeIdField(config: Any?, entityName: String): String {
    var fallback: String? = null
    for (opname in listOf("load", "remove", "update", "patch")) {
      val points = Struct.getpath(config, listOf("entity", entityName, "op", opname, "points"))
        as? List<Any?> ?: continue
      val best = ownPoint(points) ?: continue
      val names = pathParams(best)
      if (terminalParam(best) && names.isNotEmpty()) {
        return names.last()
      }
      val query = Struct.getprop(Struct.getprop(best, "args", null), "query", null) as? List<Any?>
      val reqd = (query ?: listOf()).filter { true == Struct.getprop(it, "reqd", null) }
      if (1 == reqd.size) {
        return Struct.getprop(reqd[0], "name", null).toString()
      }
      fallback = fallback ?: names.lastOrNull()
    }
    return fallback ?: "id"
  }

  // THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
  // `transform.res: `body.item`` describes an API that answers {"item": {...}}
  // and the response transform unwraps that key on the way back. Returning the
  // bare payload means the transform unwraps a property that is not there and
  // the caller gets nothing. Mirrors the go/ts/lua/php mocks.
  // The record the mock keeps: the request data without `$body`, which only the
  // wire carries, and `$action`. What the path names is the text it has there.
  private fun record(ctx: Context): MutableMap<String, Any?> {
    val out = LinkedHashMap(Helpers.toMapAny(bodyForm(ctx.reqdata)) ?: ctx.reqdata)
    for (name in ParamDef.list(ctx.point).mapNotNull { it.name }) {
      out.computeIfPresent(name) { _, _ -> sentForm(ctx.reqdata[name]) }
    }
    out.remove("\$body")
    out.remove("\$action")
    return out
  }

  // Merges what a call gives into a stored record. A list takes the stored one's
  // place, where struct's merge joins the two item by item.
  private fun takeOver(held: Any?, given: Any?): Any? {
    clearLists(held, given)
    return Struct.merge(Struct.jt(held, given))
  }

  private fun clearLists(held: Any?, given: Any?) {
    for ((key, value) in (given as? Map<*, *>).orEmpty()) {
      val old = Struct.getprop(held, key, null)
      if (value is List<*> && old is List<*>) {
        Struct.setprop(held, key, mutableListOf<Any?>())
      } else if (value is Map<*, *> && old is Map<*, *>) {
        clearLists(old, value)
      }
    }
  }

  // The key a list's response transform
  // ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
  private fun itemEnvelopeKey(restf: Any?): String? {
    val spec = restf as? List<*> ?: return null
    if (3 != spec.size || "`\$EACH`" != spec[0] || "body" != spec[1]) return null
    val merge = (spec[2] as? Map<*, *>)?.get("`\$MERGE`") as? String ?: return null
    return Regex("^`\\.([^.`\$]+)`\$").matchEntire(merge)?.groupValues?.get(1)
  }

  private fun envelope(ctx: Context?, data: Any?): Any? {
    if (null == data || null == ctx) return data
    val tm = Struct.getprop(ctx.point, "transform")
    val key = itemEnvelopeKey(Struct.getprop(tm, "res"))
    if (null != key && data is List<*>) return data.map { linkedMapOf<String, Any?>(key to it) }
    val restf = Struct.getprop(tm, "res") as? String ?: return data
    // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
    // GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
    if (!restf.startsWith("`body.") || !restf.endsWith("`") || restf.length < 8) return data
    val inner = restf.substring(6, restf.length - 1)
    if (inner.isEmpty()) return data
    var out: Any? = data
    for (seg in inner.split(".").reversed()) {
      out = linkedMapOf<String, Any?>(seg to out)
    }
    return out
  }

  override fun respond(ctx: Context, status: Int, data: Any?, extra: Map<String, Any?>?): MutableMap<String, Any?> {
    val payload = envelope(ctx, data)
    val out = linkedMapOf<String, Any?>()
    out["status"] = status
    out["statusText"] = "OK"
    out["json"] = Supplier<Any?> { payload }
    out["body"] = Transfer.STAND_IN
    if (extra != null) {
      out.putAll(extra)
    }
    return out
  }

  private fun extra(key: String, value: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    out[key] = value
    return out
  }

  private fun held(src: Map<String, Any?>?, key: String): Boolean {
    val v = if (src == null) null else Struct.getprop(src, key, null)
    return v != null && "__UNDEFINED__" != v
  }

  private fun mintId(): String {
    val r = ThreadLocalRandom.current()
    return String.format("%04x%04x%04x%04x", r.nextInt(0x10000), r.nextInt(0x10000),
      r.nextInt(0x10000), r.nextInt(0x10000))
  }

  // What an operation answers, with the links that its point hands out.
  private fun answer(ctx: Context, data: Any?): MutableMap<String, Any?> {
    val links = Struct.getprop(ctx.point, "links", null) as? List<*>
    return respond(ctx, 200, data, if (links.isNullOrEmpty()) null else extra("headers", linked(ctx, data)))
  }

  // Answers null where it needs the request's body and was not given it.
  private fun serve(ctx: Context, entity: MutableMap<String, Any?>, url: String,
    fetchdef: MutableMap<String, Any?>?, body: ByteArray?): Any? {
    if (url.startsWith(LINK_ORIGIN) || true == Transfer.transferOf(ctx, fetchdef)?.get("leg")) {
      return linkAnswer(ctx, url, fetchdef, body)
    }

    val op = ctx.op
    // A record created for an entity nothing seeded is kept for the next call.
    var entmap = Helpers.toMapAny(Struct.getprop(entity, op.entity))
    if (entmap == null) {
      entmap = linkedMapOf()
      entity[op.entity] = entmap
    }

    val far = partsFar(ctx)
    far?.answer(this, ctx, fetchdef, body)?.let { return it.answer }

    val slotkind = slotKind(ctx.config, op.entity, ctx.point, op.name)
    if ("read" == slotkind || "write" == slotkind) {
      return slotAnswer(ctx, op, entmap, fetchdef, slotkind, body)
    }

    when (op.name) {
      "load" -> {
        val found = matching(ctx, op, entmap, ctx.reqmatch)
        val ent = Struct.getelem(found, 0, null)
        if (ent == null) {
          return respond(ctx, 404, null, extra("statusText", "Not found"))
        }
        Struct.delprop(ent, "\$KEY")
        return answer(ctx, Struct.clone(ent))
      }
      "list" -> {
        val found = matching(ctx, op, entmap, ctx.reqmatch)
        for (item in found) {
          Struct.delprop(item, "\$KEY")
        }
        return answer(ctx, Struct.clone(found))
      }
      "update", "patch" -> {
        val found = matching(ctx, op, entmap, record(ctx))
        val ent = Struct.getelem(found, 0, null)
        if (ent == null) {
          // update miss: 404, never another record
          return respond(ctx, 404, null, extra("statusText", "Not found"))
        }
        if ("parts" == slotkind && body == null) {
          return null
        }
        if (ent is MutableMap<*, *>) {
          takeOver(ent, record(ctx))
        }
        Struct.delprop(ent, "\$KEY")
        val out = Struct.clone(ent)
        if ("parts" == slotkind) {
          return partsAnswer(ctx, op.entity, Struct.getprop(ent, "id", null), fetchdef, body!!) {
            answer(ctx, out)
          }
        }
        return answer(ctx, out)
      }
      "remove" -> {
        val found = matching(ctx, op, entmap, ctx.reqmatch)
        val ent = Struct.getelem(found, 0, null)
        // Remove only the first matched entity. If nothing matches, no-op. An
        // action has an endpoint of its own, which leaves the record.
        if (ent is MutableMap<*, *> && null == actionOf(ctx.point)) {
          val id = Struct.getprop(ent, "id", null)
          Struct.delprop(entmap, id)
        }
        return respond(ctx, 200, null, null)
      }
      "create" -> {
        if ("parts" == slotkind && body == null) {
          return null
        }
        buildArgs(ctx, op, ctx.reqdata)
        val id = sentForm(paramValue(ctx, ctx.point, "id")) ?: mintId()

        val held = if (null == actionOf(ctx.point)) null else Struct.getprop(entmap, id, null)
        val made = Struct.clone(record(ctx))
        val ent = if (held is MutableMap<*, *>) takeOver(held, made) else made
        if (ent is MutableMap<*, *>) {
          val entm = ent as MutableMap<String, Any?>
          entm["id"] = id
          for (idField in ownIdFields(ctx.config, op.entity)) {
            if (entm[idField] == null) {
              entm[idField] = id
            }
          }
          far?.opened(this, ctx, entm)
          Struct.setprop(entmap, id, entm)
          Struct.delprop(entm, "\$KEY")
          val out = Struct.clone(entm)
          if ("parts" == slotkind) {
            return partsAnswer(ctx, op.entity, id, fetchdef, body!!) { answer(ctx, out) }
          }
          return answer(ctx, out)
        }
        return respond(ctx, 200, ent, null)
      }
    }

    return respond(ctx, 404, null, extra("statusText", "Unknown operation"))
  }

  // What a point moves: bytes out of a slot, bytes into one, or a multipart
  // body whose binary fields each fill a slot. An unnamed raw binary write is
  // a slot's only beside an unnamed read; otherwise it is the operation's body.
  private fun slotKind(config: Any?, entityName: String?, point: Any?, opname: String): String? {
    val writes = "create" == opname || "update" == opname || "patch" == opname
    val res = Struct.getprop(point, "response", null)
    val body = Struct.getprop(point, "body", null)
    if ("load" == opname && "raw" == Struct.getprop(res, "kind", null) &&
      true == Struct.getprop(res, "binary", null)) {
      return "read"
    }
    if (writes && "raw" == Struct.getprop(body, "kind", null) &&
      true == Struct.getprop(body, "binary", null)) {
      return if (null != actionOf(point) || unnamedRead(config, entityName)) "write" else null
    }
    val fields = Struct.getprop(body, "fields", null)
    if (writes && "multipart" == Struct.getprop(body, "kind", null) && fields is List<*> &&
      fields.any { true == Struct.getprop(it, "binary", null) }) {
      return "parts"
    }
    return null
  }

  private fun unnamedRead(config: Any?, entityName: String?): Boolean =
    (Struct.getpath(config, listOf("entity", entityName ?: "", "op", "load", "points")) as? List<*>
      ?: listOf<Any?>()).any { point ->
      val res = Struct.getprop(point, "response", null)
      "raw" == Struct.getprop(res, "kind", null) && true == Struct.getprop(res, "binary", null) &&
        null == actionOf(point)
    }

  private fun slotKey(entity: Any?, id: Any?, slot: String): String = "$entity\u0000$id\u0000$slot"

  private fun seedBytes(value: Any?): ByteArray = when (value) {
    is String -> value.toByteArray(Charsets.UTF_8)
    is ByteArray -> value.clone()
    is List<*> -> ByteArray(value.size) { (value[it] as Number).toInt().toByte() }
    else -> ByteArray(0)
  }

  // The whole request body as bytes, copied: the caller keeps its own buffer.
  private fun bodyBytes(body: Any?): ByteArray = when (body) {
    is java.io.InputStream -> body.use { it.readAllBytes() }
    null -> ByteArray(0)
    is ByteArray, is String -> seedBytes(body)
    else -> seedBytes(body.toString())
  }

  // `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`, where
  // content is a string (its UTF-8), bytes, or a list of byte values. The
  // entity's unnamed slot is seeded as `$body`. A seeded digest is answered
  // as given, so a test can serve one that does not match.
  fun seedSlots(seeds: Any?) {
    if (seeds !is Map<*, *>) {
      return
    }
    for ((entity, records) in seeds) {
      if (records !is Map<*, *>) continue
      for ((id, slots) in records) {
        if (slots !is Map<*, *>) continue
        for ((slot, seed) in slots) {
          val plain = seed as? Map<*, *>
          val type = plain?.get("type")
          val stored = StoredSlot(seedBytes(if (plain == null) seed else plain["data"]),
            type as? String ?: "application/octet-stream", plain?.get("digest") as? String)
          stored.untyped = type !is String
          this.bytes[slotKey(entity, id, if ("\$body" == slot) "" else slot.toString())] = stored
        }
      }
    }
  }

  // Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
  // A file at a URL that a caller gave is in none.
  fun slots(): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for ((key, stored) in java.util.TreeMap(this.bytes)) {
      val parts = key.split("\u0000")
      if (parts.size < 3) continue
      val ent = out.getOrPut(parts[0]) { linkedMapOf<String, Any?>() } as MutableMap<String, Any?>
      val rec = ent.getOrPut(parts[1]) { linkedMapOf<String, Any?>() } as MutableMap<String, Any?>
      rec[parts[2]] = describe(tagged(stored))
    }
    return out
  }

  private fun describe(stored: StoredSlot): MutableMap<String, Any?> =
    linkedMapOf<String, Any?>("size" to stored.data.size, "type" to stored.type, "etag" to stored.etag)

  private fun sha(algorithm: String, data: ByteArray): ByteArray =
    java.security.MessageDigest.getInstance(algorithm).digest(data)

  private fun tagged(stored: StoredSlot): StoredSlot {
    if (stored.etag == null) {
      val sum = sha("SHA-256", stored.data)
      if (stored.digest == null) {
        stored.digest = "sha-256=:" + java.util.Base64.getEncoder().encodeToString(sum) + ":"
      }
      stored.etag = "\"" + java.util.HexFormat.of().formatHex(sum, 0, 16) + "\""
    }
    return stored
  }

  // An upload's Repr-Digest in SHA-256 or SHA-512, where it sends one, must
  // match what arrived.
  private fun digestHolds(header: String, data: ByteArray): Boolean {
    for ((name, alg) in listOf("sha-256" to "SHA-256", "sha-512" to "SHA-512")) {
      val m = Regex("(?:^|,)\\s*" + name + "\\s*=\\s*:([^:]*):", RegexOption.IGNORE_CASE).find(header)
      if (m != null) {
        return m.groupValues[1] == java.util.Base64.getEncoder().encodeToString(sha(alg, data))
      }
    }
    return true
  }

  private fun header(fetchdef: Map<String, Any?>?, name: String): String {
    val headers = fetchdef?.get("headers") as? Map<*, *> ?: return ""
    for ((k, v) in headers) {
      if (name.equals(k.toString(), ignoreCase = true)) {
        return v.toString().trim()
      }
    }
    return ""
  }

  private fun etagList(header: String): List<String> =
    header.split(",").map { it.trim() }.filter { it.isNotEmpty() }

  // The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), or 0.
  private fun precondition(stored: StoredSlot?, fetchdef: Map<String, Any?>?, read: Boolean): Int {
    val ifMatch = header(fetchdef, "if-match")
    if (ifMatch.isNotEmpty() && (stored == null ||
        ("*" != ifMatch && !etagList(ifMatch).contains(stored.etag)))) {
      return 412
    }
    val ifNone = header(fetchdef, "if-none-match")
    if (ifNone.isNotEmpty() && stored != null && ("*" == ifNone ||
        etagList(ifNone).any { it.removePrefix("W/") == stored.etag!!.removePrefix("W/") })) {
      return if (read) 304 else 412
    }
    return 0
  }

  // One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`: start and end, an
  // empty array where none is satisfiable, or null to answer the whole.
  private fun rangeOf(header: String, size: Long): LongArray? {
    val m = Regex("^\\s*bytes\\s*=\\s*(\\d*)\\s*-\\s*(\\d*)\\s*$", RegexOption.IGNORE_CASE)
      .matchEntire(header) ?: return null
    val (first, second) = m.destructured
    if (first.isEmpty() && second.isEmpty()) {
      return null
    }
    if (first.isEmpty()) {
      val last = second.toLong()
      return if (0L == last || 0L == size) LongArray(0)
      else longArrayOf(maxOf(0L, size - last), size - 1)
    }
    val start = first.toLong()
    val end = if (second.isEmpty()) size - 1 else second.toLong()
    if (size <= start) {
      return LongArray(0)
    }
    return if (end < start) null else longArrayOf(start, minOf(end, size - 1))
  }

  // An answer of bytes, a stream as a transport that streams gives one.
  private fun bytesAnswer(status: Int, statusText: String, headers: MutableMap<String, Any?>,
    data: ByteArray?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>("status" to status, "statusText" to statusText,
      "headers" to headers)
    if (data != null) {
      val stream = java.io.ByteArrayInputStream(data)
      out["body"] = stream
      out["stream"] = stream
    }
    return out
  }

  // The record a slot point names by its path parameters. A point with none
  // names the entity's one record: the first by key, where more are held.
  private fun slotRecord(ctx: Context, op: Operation, entmap: MutableMap<String, Any?>): Any? {
    val args = linkedMapOf<String, Any?>()
    for (name in pathParams(ctx.point)) {
      args[name] = paramValue(ctx, ctx.point, name)
    }
    val ent = if (args.isEmpty()) {
      Struct.keysof(entmap).firstOrNull()?.let { entmap[it] }
    } else {
      Struct.getelem(matching(ctx, op, entmap, args), 0, null)
    }
    if (ent != null) {
      Struct.delprop(ent, "\$KEY")
    }
    return ent
  }

  private fun slotAnswer(ctx: Context, op: Operation, entmap: MutableMap<String, Any?>,
    fetchdef: MutableMap<String, Any?>?, way: String, data: ByteArray?): Any? {
    val ent = slotRecord(ctx, op, entmap)
      ?: return respond(ctx, 404, null, extra("statusText", "Not found"))
    val slot = Struct.getpath(ctx.point, listOf("select", "\$action")) as? String ?: ""
    val key = slotKey(op.entity, Struct.getprop(ent, "id", null), slot)
    var stored = this.bytes[key]
    if (stored != null) {
      tagged(stored)
    }

    if ("write" == way) {
      if (data == null) {
        return null
      }
      if (0 != precondition(stored, fetchdef, false)) {
        return respond(ctx, 412, null, extra("statusText", "Precondition Failed"))
      }
      if (!digestHolds(header(fetchdef, "repr-digest"), data)) {
        return respond(ctx, 400, null, extra("statusText", "Digest Mismatch"))
      }
      val type = header(fetchdef, "content-type")
      val written = tagged(StoredSlot(data, type.ifEmpty { "application/octet-stream" }, null))
      this.bytes[key] = written
      explainSlot(ctx, written)
      return respond(ctx, 200, Struct.clone(ent),
        extra("headers", linkedMapOf<String, Any?>("etag" to written.etag)))
    }

    return if (stored == null) respond(ctx, 404, null, extra("statusText", "Not found"))
    else readAnswer(ctx, stored, fetchdef, Struct.getpath(ctx.point, listOf("response", "media")))
  }

  // A stored slot, whole or a range of it, as the request's conditions ask.
  private fun readAnswer(ctx: Context, stored: StoredSlot, fetchdef: Map<String, Any?>?, media: Any?):
    MutableMap<String, Any?> {
    explainSlot(ctx, stored)

    val size = stored.data.size.toLong()
    val failed = precondition(stored, fetchdef, true)
    if (412 == failed) {
      return bytesAnswer(412, "Precondition Failed", linkedMapOf(), null)
    }
    if (304 == failed) {
      return bytesAnswer(304, "Not Modified", linkedMapOf<String, Any?>("etag" to stored.etag), null)
    }

    val ifRange = header(fetchdef, "if-range")
    val range = if (ifRange.isEmpty() || ifRange == stored.etag)
      rangeOf(header(fetchdef, "range"), size) else null
    if (range != null && range.isEmpty()) {
      return bytesAnswer(416, "Range Not Satisfiable",
        linkedMapOf<String, Any?>("content-range" to "bytes */$size"), null)
    }
    val headers = linkedMapOf<String, Any?>("etag" to stored.etag, "accept-ranges" to "bytes",
      "repr-digest" to stored.digest,
      "content-type" to if (stored.untyped && media is String) media else stored.type)
    if (range != null) {
      headers["content-length"] = (range[1] - range[0] + 1).toString()
      headers["content-range"] = "bytes ${range[0]}-${range[1]}/$size"
      return bytesAnswer(206, "Partial Content", headers,
        stored.data.copyOfRange(range[0].toInt(), range[1].toInt() + 1))
    }
    headers["content-length"] = size.toString()
    return bytesAnswer(200, "OK", headers, stored.data.clone())
  }

  // The far end of uploads in parts, where this SDK has their plugin.
  private fun partsFar(ctx: Context): BinaryMock.PartsFar? = ctx.client?.binaryFeature?.parts()

  override fun records(entity: String): MutableMap<String, Any?> =
    Helpers.toMapAny(Struct.getprop(this.entities, entity, null)) ?: linkedMapOf()

  override fun store(entity: String, id: Any?, slot: String, data: ByteArray) {
    val stored = tagged(StoredSlot(data, BYTES, null))
    stored.untyped = true
    this.bytes[slotKey(entity, id, slot)] = stored
  }

  // Puts a link into the record, or its headers, for each slot the point names,
  // and with one to write by what its form and its completion take. An action's
  // is always new. Any other record keeps the one it states, and has none for
  // a slot that holds nothing to read.
  override fun linked(ctx: Context, answer: Any?): Map<String, Any?> {
    val headers = linkedMapOf<String, Any?>()
    val links = Struct.getprop(ctx.point, "links", null) as? List<Map<String, Any?>> ?: listOf()
    val feature = ctx.client?.binaryFeature
    for (record in answer as? List<*> ?: listOf(answer)) {
      for (fact in links) {
        val url = fact["url"] as String
        val session = fact["session"]
        val write = "write" == fact["dir"]
        val key = slotKey(ctx.op.entity, Struct.getprop(record, "id", null), fact["slot"].toString())
        if (session != null && (!write || feature?.spoken(session) == null)) continue
        if (null == actionOf(ctx.point) &&
          (!lacks(record, url) || (!write && !this.bytes.containsKey(key)))) continue
        val at = System.currentTimeMillis() + LINK_LASTS
        put(record, headers, url, minted(key, (session ?: fact["dir"]).toString(), at,
          if (session == null) "" else mintId()))
        (fact["expires"] as? String)?.let {
          put(record, headers, it, endStated(it, typeOf(ctx, it), at))
        }
        (fact["fields"] as? String)?.let { put(record, headers, it, Struct.jm("key", mintId())) }
        val taken = Struct.getpath(fact, listOf("complete", "fields")) as? Map<*, *>
        for (path in taken.orEmpty().values) {
          if (lacks(record, path)) put(record, headers, path.toString(), mintId())
        }
      }
    }
    return headers
  }

  private fun lacks(record: Any?, path: Any?): Boolean =
    Struct.getpath(record, path).let { it == null || it === Struct.UNDEF }

  private fun put(record: Any?, headers: MutableMap<String, Any?>, path: String, value: Any?) {
    if (path.startsWith("header:")) headers[path.substring(7).lowercase()] = value.toString()
    else Struct.setpath(record, path, value)
  }

  private fun typeOf(ctx: Context, name: String): Any? =
    (Struct.getpath(ctx.config, listOf("entity", ctx.op.entity, "fields")) as? List<*>).orEmpty()
      .find { name == Struct.getprop(it, "name", null) }?.let { Struct.getprop(it, "type", null) }

  // When a link ends, as an answer states it there: how many seconds are left
  // where the name says so, else a time, as a number where the field holds one.
  private fun endStated(path: String, type: Any?, at: Long): Any = when {
    LASTING.containsMatchIn(path) -> (at - System.currentTimeMillis() + 999) / 1000
    NUMERIC.containsMatchIn(type.toString()) -> at / 1000
    else -> Media.timeText(at)
  }

  // The link to a slot, for a direction or a kind of upload session, until a
  // time: signed, as storage signs one. Each session has a name of its own.
  private fun minted(key: String, use: String, at: Long, upload: String): String {
    val path = "/" + key.split("\u0000").joinToString("/") { Struct.escurl(it) }
    val sum = sha("SHA-256", listOf(this.secret, use, path, at, upload).joinToString(" ").toByteArray())
    return LINK_ORIGIN + path + "?" + (if (upload.isEmpty()) "" else "upload=$upload&") +
      "expires=" + at + "&signature=" + HexFormat.of().formatHex(sum, 0, 16)
  }

  // The key of the slot that a link of the mock's names.
  private fun slotAt(url: URI): String = url.rawPath.substring(1).split("/")
    .joinToString("\u0000") { URLDecoder.decode(it.replace("+", "%2B"), Charsets.UTF_8) }

  private fun asked(url: URI, name: String): String =
    url.rawQuery.orEmpty().split("&").find { it.startsWith("$name=") }?.substringAfter("=") ?: ""

  private fun endOf(url: URI): Long = asked(url, "expires").toLongOrNull() ?: 0L

  // What storage beside the API answers at a link: a minted one for the slot
  // it was signed for, one that an answer held for the slot of its call, and
  // one that the caller gave for what was put there.
  private fun linkAnswer(ctx: Context, url: String, fetchdef: MutableMap<String, Any?>?,
    body: ByteArray?): Any? {
    val transfer = Transfer.transferOf(ctx, fetchdef)
    val fact = transfer?.get("link")
    val session = Struct.getprop(fact, "session", null)
    val writes = "GET" != (fetchdef?.get("method") ?: "GET").toString()
    if (session != null) {
      return sessionAnswer(ctx, url, fetchdef, session, transfer?.get("size") as? Long, body)
    }
    val data = ctx.result?.resdata ?: ctx.data
    var key = if (ctx.entity == null) url else slotKey(ctx.op.entity, Struct.getprop(data, "id", null),
      Struct.getprop(fact, "slot", "").toString())
    if (url.startsWith(LINK_ORIGIN)) {
      val at = URI(url)
      key = slotAt(at)
      if (url != minted(key, if (writes) "write" else "read", endOf(at), "")) {
        return textAnswer(403, "Forbidden", "The signature does not match.")
      }
      if (endOf(at) <= System.currentTimeMillis()) {
        return textAnswer(403, "Forbidden", "The link has expired.")
      }
    }
    if (writes) {
      return body?.let {
        linkTakes(ctx, key, Struct.getpath(fact, listOf("send", "file")) as? String, fetchdef, it)
      }
    }
    val stored = this.bytes[key] ?: return textAnswer(404, "Not found", "The link names no file.")
    return readAnswer(ctx, tagged(stored), fetchdef, Struct.getprop(fact, "media", null))
  }

  // What the far end of an upload session answers, at a URL that the mock handed
  // out for one: the plugin of its dialect reads the request and words the answer.
  // The slot gets its file once the whole size is here.
  private fun sessionAnswer(ctx: Context, url: String, fetchdef: Map<String, Any?>?, dialect: Any,
    size: Long?, body: ByteArray?): Any? {
    val far = ctx.client!!.binaryFeature!!.spoken(dialect)!!
    val at = URI(url)
    val named = asked(at, "upload")
    val upload = if (this.uploads.containsKey(url)) this.uploads[url] else HeldUpload()
    if (upload == null || named.isEmpty() || !url.startsWith(LINK_ORIGIN) ||
      endOf(at) <= System.currentTimeMillis() ||
      url != minted(slotAt(at), dialect.toString(), endOf(at), named)) {
      return textAnswer(404, "Not found", "The URL names no upload session.")
    }

    val sent = (fetchdef?.get("headers") as? Map<*, *>).orEmpty().entries
      .associate { it.key.toString().lowercase() to it.value.toString() }
    val asked = far.farAsked(fetchdef?.get("method").toString(), sent)
    val append = "append" == asked.phase
    if (append && !upload.complete && body == null) return null
    this.uploads[url] = if ("abandon" == asked.phase) null else upload
    if (append && !upload.complete) {
      if (asked.offset != upload.size) {
        return textAnswer(409, "Conflict", "The session holds " + upload.size + " bytes.")
      }
      upload.data.writeBytes(body!!)
      upload.size += body.size
    }
    val key = slotAt(at).split("\u0000")
    if (!upload.complete && size == upload.size && (append || !far.signals)) {
      upload.complete = true
      store(key[0], key[1], key[2], upload.data.toByteArray())
      upload.data.reset()
    }

    val answer = far.farAnswer(BinaryMock.Held(asked.phase, upload.size, size, upload.complete,
      Media.timeText(endOf(at)), Struct.clone(records(key[0])[key[1]])))
    val headers = linkedMapOf<String, Any?>()
    if (answer.json != null) headers["content-type"] = "application/json"
    headers.putAll(answer.headers)
    val out = bytesAnswer(answer.status, "", headers, answer.json?.let { Struct.jsonify(it).toByteArray() })
    out["json"] = Supplier { answer.json }
    return out
  }

  private fun textAnswer(status: Int, statusText: String, text: String): MutableMap<String, Any?> =
    bytesAnswer(status, statusText, linkedMapOf("content-type" to "text/plain"), text.toByteArray())

  // The file that a write carries: its body, or that part of a form.
  override fun sent(fetchdef: Map<String, Any?>?, body: ByteArray?, field: String?): BinaryMock.Sent? {
    val type = header(fetchdef, "content-type")
    val data = body ?: ByteArray(0)
    val name = field?.ifEmpty { null } ?: "file"
    val file = if (!type.startsWith("multipart/form-data", ignoreCase = true))
      StoredSlot(data, type.ifEmpty { BYTES }, null)
    else multipartParts(data, type)?.find { name == it.first }?.second ?: return null
    return BinaryMock.Sent(file.data, file.type, tagged(file).etag!!)
  }

  // Keeps the file that a write at a link carries, or the part of one.
  private fun linkTakes(ctx: Context, key: String, field: String?, fetchdef: Map<String, Any?>?,
    body: ByteArray): MutableMap<String, Any?> {
    val file = sent(fetchdef, body, field)
      ?: return textAnswer(400, "Bad Request", "The form holds no file.")
    val headers = linkedMapOf<String, Any?>("etag" to file.etag)
    val taken = partsFar(ctx)?.takes(this, ctx, file)
    if (taken == null) this.bytes[key] = tagged(StoredSlot(file.data, file.type ?: BYTES, null))
    else headers.putAll(taken)
    return bytesAnswer(200, "OK", headers, null)
  }

  // The parts of a multipart body by name, each with its declared content type
  // and its bytes. Null where it cannot be read as one.
  private fun multipartParts(body: ByteArray, type: String): List<Pair<String, StoredSlot>>? {
    val b = Regex("boundary=(?:\"([^\"]+)\"|([^;\\s]+))", RegexOption.IGNORE_CASE).find(type) ?: return null
    val delim = "--" + b.groupValues[1].ifEmpty { b.groupValues[2] }
    val text = String(body, Charsets.ISO_8859_1)
    val parts = mutableListOf<Pair<String, StoredSlot>>()
    var at = text.indexOf(delim)
    while (0 <= at) {
      val start = at + delim.length
      if (text.startsWith("--", start)) return parts
      val next = text.indexOf("\r\n" + delim, start)
      if (next < 0) return null
      val part = text.substring(start + 2, next)
      val split = part.indexOf("\r\n\r\n")
      if (split < 0) return null
      val head = part.substring(0, split)
      val name = Regex("^content-disposition:[^\r\n]*;\\s*name=\"([^\"]*)\"",
        setOf(RegexOption.IGNORE_CASE, RegexOption.MULTILINE)).find(head)
      if (name != null) {
        val ctype = Regex("^content-type:\\s*([^\r\n]*)$",
          setOf(RegexOption.IGNORE_CASE, RegexOption.MULTILINE)).find(head)
        val from = start + 2 + split + 4
        parts.add(name.groupValues[1] to StoredSlot(body.copyOfRange(from, next),
          ctype?.groupValues?.get(1)?.trim()?.ifEmpty { null } ?: BYTES, null))
      }
      at = next + 2
    }
    return null
  }

  // A multipart write fills a slot per binary field, named for the field.
  private fun partsAnswer(ctx: Context, entity: Any?, id: Any?, fetchdef: MutableMap<String, Any?>?,
    body: ByteArray, answer: () -> Any?): Any? {
    val fields = Struct.getpath(ctx.point, listOf("body", "fields")) as? List<*> ?: listOf<Any?>()
    val binary = fields.filter { true == Struct.getprop(it, "binary", null) }
      .map { Struct.getprop(it, "name", null).toString() }
    val parts = multipartParts(body, header(fetchdef, "content-type"))
      ?: return respond(ctx, 400, null, extra("statusText", "Bad Request"))
    for ((name, stored) in parts) {
      if (name in binary) this.bytes[slotKey(entity, id, name)] = tagged(stored)
    }
    return answer()
  }

  private fun explainSlot(ctx: Context, stored: StoredSlot) {
    val explain = ctx.ctrl.explain ?: return
    val test = (explain["test"] as? Map<String, Any?>)?.let { LinkedHashMap(it) } ?: linkedMapOf()
    test["slot"] = describe(stored)
    explain["test"] = test
  }

  // makeNetsim wraps a transport with simulated network conditions.
  private fun makeNetsim(net: MutableMap<String, Any?>, inner: FetcherFn): FetcherFn {
    this.netcalls = 0
    val faults = Transfer.bodyFaults(net["body"]) { ms -> FeatureOptions.fwait(net, null, ms) }

    return { ctx, url, fetchdef ->
      val call = synchronized(this.lock) {
        this.netcalls++
        this.netcalls
      }

      if (FeatureOptions.foptBool(net, "offline", false)) {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        throw ctx.makeError(
          "netsim_offline",
          "Simulated network offline (URL was: \"$url\")",
        )
      }
      if (call <= FeatureOptions.foptInt(net, "errorTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        throw ctx.makeError("netsim_conn", "Simulated connection error (call $call)")
      }
      if (call <= FeatureOptions.foptInt(net, "failTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        val status = FeatureOptions.foptInt(net, "failStatus", 503)
        val out = linkedMapOf<String, Any?>()
        out["status"] = status
        out["statusText"] = "Simulated Failure"
        out["body"] = Transfer.STAND_IN
        out["json"] = Supplier<Any?> { null }
        out["headers"] = linkedMapOf<String, Any?>()
        out
      } else {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        faults.apply(ctx, inner(ctx, url, fetchdef), fetchdef)
      }
    }
  }

  private fun pickLatency(net: MutableMap<String, Any?>): Int {
    val l = net["latency"]
    if (l == null) {
      return 0
    }
    if (l is MutableMap<*, *>) {
      val lm = l as MutableMap<String, Any?>
      val min = FeatureOptions.foptInt(lm, "min", 0)
      val max = FeatureOptions.foptInt(lm, "max", min)
      if (max <= min) {
        return min
      }
      return min + ((max - min) shr 1)
    }
    val fixed = FeatureOptions.foptInt(net, "latency", 0)
    return if (fixed < 0) 0 else fixed
  }

  private fun netSleep(ctx: Context, fetchdef: MutableMap<String, Any?>, net: MutableMap<String, Any?>, ms: Int) {
    if (FeatureOptions.fwait(net, fetchdef, ms)) {
      throw ctx.makeError("request_aborted", "request aborted")
    }
  }

  // The stored records a call means. The route it took may ask for more than
  // the one buildArgs reads, or take it from the entity. Most seeds name no
  // parent, so that rules out only a record that holds another value.
  private fun matching(ctx: Context, op: Operation, entmap: MutableMap<String, Any?>,
    args: MutableMap<String, Any?>?): List<Any?> {
    val found = Struct.select(entmap, buildArgs(ctx, op, args))
    if (ctx.point == null || null != actionOf(ctx.point)) {
      return found
    }

    val needs = linkedMapOf<String, String>()
    for (kind in listOf("params", "query")) {
      for (arg in Struct.getpath(ctx.point, listOf("args", kind)) as? List<Any?> ?: listOf()) {
        val name = Struct.getprop(arg, "name", null).toString()
        val value = if ("query" == kind) args?.get(name) else paramValue(ctx, ctx.point, name)
        if (true == Struct.getprop(arg, "reqd", null) && "id" != name && value != null) {
          needs[name] = wireText(value)
        }
      }
    }

    val idfrom = Struct.getpath(ctx.config, listOf("entity", op.entity, "id", "from"))
    return found.filter { ent ->
      needs.all { (name, value) ->
        val nested = (Struct.getprop(idfrom, name, null) as? String)?.let { Struct.getpath(ent, it) }
        val held = listOf(Struct.getprop(ent, name, null), nested)
          .filter { it != null && it !== Struct.UNDEF && !Struct.isnode(it) }
          .map { wireText(it) }
        held.isEmpty() || held.contains(value)
      }
    }
  }

  // An id is compared as text: the call or the record may hold it as a number.
  private fun idForms(value: Any?): List<Any?> {
    val text = wireText(value)
    if (text.isNotEmpty() && text.all { it in '0'..'9' }) {
      return listOf(Struct.jm("`\$LIKE`", "^$text$"))
    }
    return if (value is Number) listOf(value, text) else listOf(sentForm(value))
  }

  private fun buildArgs(ctx: Context, op: Operation, args: MutableMap<String, Any?>?): Any? {
    val opname = op.name

    val points = Struct.getpath(
      ctx.config,
      listOf("entity", if (ctx.entity == null) "" else ctx.entity!!.name, "op", opname, "points"),
    )
    val point = ownPoint(points as? List<Any?> ?: listOf())

    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    val compared = listOf("id") + listOf("params", "query").flatMap { kind ->
      (Struct.getpath(point, listOf("args", kind)) as? List<Any?> ?: listOf())
        .filter { true == Struct.getprop(it, "reqd", null) }
        .map { Struct.getprop(it, "name", null).toString() }
    }

    val qand = Struct.jt()
    val q = Struct.jm("`\$AND`", qand)

    val entityName = if (ctx.entity == null) "" else ctx.entity!!.name
    val idfrom = Struct.getpath(ctx.config, listOf("entity", entityName, "id", "from"))

    val names = if (args == null) mutableListOf() else Struct.keysof(args).toMutableList()

    // With no id in the call, the entity's held id (or composite parts) stands in.
    if (args == null || args["id"] == null) {
      val declared = Struct.getpath(ctx.config, listOf("entity", entityName, "id", "parts"))
      val parts: List<Any?> = if (declared is List<*>) declared else if ("list" == opname) listOf() else listOf("id")
      for (part in parts) {
        val pname = part.toString()
        if (!names.contains(pname) && (held(ctx.match, pname) || held(ctx.data, pname))) {
          names.add(pname)
        }
      }
    }

    for (key in names) {
      if (compared.contains(key)) {
        val v = paramValue(ctx, ctx.point, key)
        val ka = Struct.getprop(op.alias, key)

        val kf = Struct.getprop(idfrom, key)

        val qor = Struct.jt()
        for (form in idForms(v)) {
          qor.add(Struct.jm(key, form))
          if (ka is String) {
            qor.add(Struct.jm(ka, form))
          }

          // An alternative, never a replacement: a seed keeping the parameter
          // flat is still found.
          if (kf is String && key != kf) {
            var nest: Any? = form
            for (seg in kf.split(".").reversed()) {
              nest = Struct.jm(seg, nest)
            }
            qor.add(nest)
          }
        }

        qand.add(Struct.jm("`\$OR`", qor))
      }
    }

    if (ctx.ctrl.explain != null) {
      ctx.ctrl.explain!!["test"] = Struct.jm("query", q)
    }

    return q
  }
}
