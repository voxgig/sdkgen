@file:Suppress("UNCHECKED_CAST")

package KOTLINPACKAGE.feature.binary.plugin.session_parts

import java.io.ByteArrayOutputStream

import KOTLINPACKAGE.core.BinaryMock
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Heard
import KOTLINPACKAGE.feature.binary.BinarySessions
import KOTLINPACKAGE.feature.binary.HEADER
import KOTLINPACKAGE.utility.paramValue
import KOTLINPACKAGE.utility.struct.Struct
import KOTLINPACKAGE.utility.wireText

// How large the parts are of an upload whose create says nothing of it.
private const val PART_SIZE = 8388608L

private fun asMap(value: Any?): Map<String, Any?> = value as? Map<String, Any?> ?: mapOf()

// What the way says of its call, with what the mock has of the upload. A part has no
// bytes while only its link has been asked for.
private class Parted(val of: Heard.Of, val at: String, val record: MutableMap<String, Any?>,
  val session: Map<String, Any?>, val parts: MutableList<MutableMap<String, Any?>>) {

  val there: List<Map<String, Any?>>
    get() = this.parts.take(Math.toIntExact(this.of.count)).filter { it["data"] != null }

  fun op(role: String): Map<String, Any?> = asMap(this.session[role])

  fun part(): Map<String, Any?> = this.parts.getOrNull(this.of.index) ?: mapOf()

  fun put(part: MutableMap<String, Any?>) {
    while (this.parts.size <= this.of.index) this.parts.add(linkedMapOf())
    this.parts[this.of.index] = part
  }
}

private fun factOf(ctx: Context, entity: String): Map<String, Any?> =
  asMap(Struct.getpath(ctx.config, listOf("entity", entity)))

// An entity's key: the `name` in a match, or the `field` in a record.
private fun idOf(fact: Map<String, Any?>, which: String): String =
  asMap(fact["id"])[which] as? String ?: "id"

private fun uploadKey(entity: String, key: Any?): String = entity + "\u0000" + wireText(key)

// None where the upload has ended, or its record is gone.
private fun uploadOf(mock: BinaryMock, ctx: Context, of: Heard.Of): Parted? {
  val fact = factOf(ctx, of.entity)
  val at = uploadKey(of.entity, of.key)
  val field = idOf(fact, "field")
  val record = mock.records(of.entity).values
    .find { wireText(of.key) == wireText(asMap(it)[field]) } as? MutableMap<String, Any?>
  if (at !in mock.parts) mock.parts[at] = mutableListOf()
  val parts = mock.parts[at]
  return if (record == null || parts == null) null
  else Parted(of, at, record, asMap(fact["session"]), parts)
}

// The paths that an operation, or an entry of a list, takes its values from.
private fun pathsIn(texts: Any?): List<String> =
  (if (texts is String) listOf(texts) else asMap(texts).values.map { it.toString() }).filter { "{" !in it }

// Puts a value at each of these paths where the record has none, as the API would.
private fun fill(record: MutableMap<String, Any?>, paths: List<String>, value: Any? = null) {
  for (path in paths) {
    if (!path.startsWith(HEADER) && BinarySessions.valueAt(path, record, null) == null) {
      Struct.setpath(record, path, value ?: (wireText(record["id"]) + "-" + path))
    }
  }
}

// The record of another entity that an upload's own names, else the first there is.
private fun beside(mock: BinaryMock, entity: String, record: Map<String, Any?>): Map<String, Any?>? {
  val all = mock.records(entity)
  return (all[wireText(record[entity + "_id"])] ?: all.keys.minOrNull()?.let { all[it] }) as? Map<String, Any?>
}

// The last part ends an upload that no operation completes.
private fun keep(mock: BinaryMock, upload: Parted, sent: BinaryMock.Sent): Map<String, Any?> {
  val headers = pathsIn(upload.op("complete")["item"]).filter { it.startsWith(HEADER) }
    .associate { it.substring(HEADER.length).lowercase() to sent.etag }
  upload.put(linkedMapOf("data" to sent.data, "record" to asMap(upload.part()["record"]) + headers))
  val count = upload.of.count
  if (upload.op("complete").isEmpty() && upload.of.index + 1L == count &&
    count == upload.there.size.toLong()) {
    join(mock, upload)
    mock.parts.remove(upload.at)
  }
  return headers
}

private fun join(mock: BinaryMock, upload: Parted) {
  val slot = upload.op("slot")
  val entity = upload.of.entity
  val to = slot["entity"] as? String ?: entity
  val made = if (to == entity) upload.record else beside(mock, to, upload.record)
  if (slot.isEmpty() || made == null) return
  val file = ByteArrayOutputStream()
  upload.there.forEach { file.writeBytes(it["data"] as ByteArray) }
  mock.store(to, made["id"], slot["action"] as? String ?: "", file.toByteArray())
}

/** The far end of uploads in parts, as the mock of test mode stands for it. */
internal object PartsFar : BinaryMock.PartsFar {

  // Answers a call of the way's. Any other is the mock's to answer.
  override fun answer(mock: BinaryMock, ctx: Context, fetchdef: Map<String, Any?>?, body: ByteArray?):
    BinaryMock.Told? {
    val of = ctx.ctrl.heard?.of
    if (of == null) {
      ended(mock, ctx)
      return null
    }
    val upload = uploadOf(mock, ctx, of)
      ?: return BinaryMock.Told(mock.respond(ctx, 404, null, mapOf("statusText" to "Not found")))
    return when (of.role) {
      "part" -> part(mock, ctx, upload, fetchdef, body)
      "complete" -> BinaryMock.Told(complete(mock, ctx, upload))
      "held" -> BinaryMock.Told(mock.respond(ctx, 200, upload.there.mapTo(mutableListOf()) { it["record"] }, null))
      else -> null
    }
  }

  // The call with which the model gives an upload up is the caller's own.
  private fun ended(mock: BinaryMock, ctx: Context) {
    val fact = factOf(ctx, ctx.op.entity)
    val abort = asMap(asMap(fact["session"])["abort"])
    val action = asMap(Struct.getprop(ctx.point, "select", null))["\$action"]
    if (ctx.op.name == abort["op"] && abort["entity"] == null && action == abort["action"]) {
      mock.parts[uploadKey(ctx.op.entity, paramValue(ctx, ctx.point, idOf(fact, "name")))] = null
    }
  }

  // An upload begins with its record, which has what its operations take from it.
  override fun opened(mock: BinaryMock, ctx: Context, record: MutableMap<String, Any?>) {
    val fact = factOf(ctx, ctx.op.entity)
    val session = asMap(fact["session"])
    if (BinarySessions.PARTS != session["dialect"] ||
      asMap(Struct.getprop(ctx.point, "select", null))["\$action"] != null) return
    mock.parts.remove(uploadKey(ctx.op.entity, record[idOf(fact, "field")]))
    for (role in listOf("part", "complete", "abort", "held")) {
      fill(record, pathsIn(asMap(session[role])["fields"]))
    }
    val size = asMap(session["size"])
    val most = (size["max"] as? Number)?.toLong() ?: PART_SIZE
    (size["part"] as? String)?.let { fill(record, pathsIn(it), minOf(most, PART_SIZE)) }
  }

  private fun part(mock: BinaryMock, ctx: Context, upload: Parted, fetchdef: Map<String, Any?>?,
    body: ByteArray?): BinaryMock.Told {
    val stated = upload.op("part")
    val bytes = asMap(stated["bytes"])
    val link = "link" == bytes["kind"]
    if (!link && body == null) return BinaryMock.Told(null)
    val number = ((stated["first"] as? Number)?.toLong() ?: 1L) + upload.of.index
    val told = if (upload.op("complete").isEmpty() && stated["entity"] == null)
      Struct.clone(upload.record) as MutableMap<String, Any?>
    else linkedMapOf<String, Any?>("id" to wireText(upload.record["id"]) + "-" + number)
    fill(told, pathsIn(upload.op("complete")["item"]))
    upload.put(linkedMapOf("record" to linkedMapOf<String, Any?>("number" to number).also { it.putAll(told) }))
    val headers = if (link) mock.linked(ctx, told)
    else keep(mock, upload, mock.sent(fetchdef, body, bytes["field"] as? String)!!)
    return BinaryMock.Told(mock.respond(ctx, 200, told, mapOf("headers" to headers)))
  }

  // Takes the bytes of a part at its link. Null where they are of no part.
  override fun takes(mock: BinaryMock, ctx: Context, sent: BinaryMock.Sent): Map<String, Any?>? {
    val of = ctx.ctrl.heard?.of ?: return null
    return uploadOf(mock, ctx, of)?.let { keep(mock, it, sent) } ?: mapOf()
  }

  private fun complete(mock: BinaryMock, ctx: Context, upload: Parted): Map<String, Any?> {
    val entity = upload.op("complete")["entity"] as? String
    val has = upload.there.size
    val count = upload.of.count
    val made = if (entity == null) upload.record else beside(mock, entity, upload.record)
    if (has < count || made == null) {
      return mock.respond(ctx, 400, null, mapOf("statusText" to
        if (has < count) "The upload has $has of its $count parts"
        else "The mock has no $entity for the upload to go to"))
    }
    join(mock, upload)
    mock.parts[upload.at] = null
    return mock.respond(ctx, 200, Struct.clone(made), null)
  }
}
