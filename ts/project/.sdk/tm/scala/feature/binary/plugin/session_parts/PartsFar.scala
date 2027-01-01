package SCALAPACKAGE.feature.binary

import java.io.ByteArrayOutputStream
import java.util.{ArrayList, LinkedHashMap, Locale, List => JList, Map => JMap}
import SCALAPACKAGE.core.{BinaryMock, Context, Heard}
import SCALAPACKAGE.utility.{Param, Plain}
import SCALAPACKAGE.utility.struct.Struct

// The far end of uploads in parts, as the mock of test mode stands for it.
private[binary] object PartsFar extends BinaryMock.PartsFar {

  import BinarySessions.{Header, asMap}

  // How large the parts are of an upload whose create says nothing of it.
  private val PartSize = 8388608L

  // What the way says of its call, with what the mock has of the upload. A part has no
  // bytes while only its link has been asked for.
  private final class Parted(val of: Heard.Of, val at: String, val record: JMap[String, Object],
      session: JMap[String, Object], parts: JList[JMap[String, Object]]) {

    def there: Seq[JMap[String, Object]] = {
      val all = parts.toArray(new Array[JMap[String, Object]](0)).toSeq
      all.take(Math.toIntExact(of.count)).filter(_.get("data") != null)
    }

    def op(role: String): JMap[String, Object] = asMap(session.get(role))

    def part: JMap[String, Object] = if (of.index < parts.size) parts.get(of.index) else JMap.of()

    def put(part: JMap[String, Object]): Unit = {
      while (parts.size <= of.index) parts.add(new LinkedHashMap[String, Object]())
      parts.set(of.index, part)
    }
  }

  private def factOf(ctx: Context, entity: String): JMap[String, Object] =
    asMap(Struct.getpath(ctx.config, java.util.List.of("entity", entity)))

  // An entity's key: the `name` in a match, or the `field` in a record.
  private def idOf(fact: JMap[String, Object], which: String): String = asMap(fact.get("id")).get(which) match {
    case named: String => named
    case _ => "id"
  }

  private def uploadKey(entity: String, key: Object): String = entity + "\u0000" + Plain.wireText(key)

  // None where the upload has ended, or its record is gone.
  private def uploadOf(mock: BinaryMock, ctx: Context, of: Heard.Of): Parted = {
    val fact = factOf(ctx, of.entity)
    val at = uploadKey(of.entity, of.key)
    val field = idOf(fact, "field")
    val key = Plain.wireText(of.key)
    val record = mock.records(of.entity).values.stream()
      .filter(one => key == Plain.wireText(asMap(one).get(field))).findFirst().orElse(null)
    if (!mock.parts.containsKey(at)) mock.parts.put(at, new ArrayList[JMap[String, Object]]())
    val parts = mock.parts.get(at)
    if (record == null || parts == null) null
    else new Parted(of, at, record.asInstanceOf[JMap[String, Object]], asMap(fact.get("session")), parts)
  }

  // The paths that an operation, or an entry of a list, takes its values from.
  private def pathsIn(texts: Object): Seq[String] = (texts match {
    case one: String => Seq(one)
    case many => asMap(many).values.toArray.toSeq.map(String.valueOf)
  }).filter(!_.contains("{"))

  // Puts a value at each of these paths where the record has none, as the API would.
  private def fill(record: JMap[String, Object], paths: Seq[String], value: Object = null): Unit =
    for (path <- paths) {
      if (!path.startsWith(Header) && BinarySessions.valueAt(path, record, null) == null) {
        Struct.setpath(record, path, if (value == null) Plain.wireText(record.get("id")) + "-" + path else value)
      }
    }

  // The record of another entity that an upload's own names, else the first there is.
  private def beside(mock: BinaryMock, entity: String, record: JMap[String, Object]): JMap[String, Object] = {
    val all = mock.records(entity)
    val named = all.get(Plain.wireText(record.get(entity + "_id")))
    val one = if (named != null) named else all.keySet.stream().sorted().findFirst().map(all.get).orElse(null)
    one.asInstanceOf[JMap[String, Object]]
  }

  // The last part ends an upload that no operation completes.
  private def keep(mock: BinaryMock, upload: Parted, sent: BinaryMock.Sent): JMap[String, Object] = {
    val headers = new LinkedHashMap[String, Object]()
    for (path <- pathsIn(upload.op("complete").get("item")) if path.startsWith(Header)) {
      headers.put(path.substring(Header.length).toLowerCase(Locale.ROOT), sent.etag)
    }
    val record = new LinkedHashMap[String, Object](asMap(upload.part.get("record")))
    record.putAll(headers)
    val part = new LinkedHashMap[String, Object]()
    part.put("data", sent.data)
    part.put("record", record)
    upload.put(part)
    val count = upload.of.count
    if (upload.op("complete").isEmpty && upload.of.index + 1L == count && count == upload.there.size) {
      join(mock, upload)
      mock.parts.remove(upload.at)
    }
    headers
  }

  private def join(mock: BinaryMock, upload: Parted): Unit = {
    val slot = upload.op("slot")
    val entity = upload.of.entity
    val to = slot.get("entity") match { case named: String => named; case _ => entity }
    val made = if (to == entity) upload.record else beside(mock, to, upload.record)
    if (!slot.isEmpty && made != null) {
      val file = new ByteArrayOutputStream()
      upload.there.foreach(part => file.writeBytes(part.get("data").asInstanceOf[Array[Byte]]))
      val action = slot.get("action") match { case named: String => named; case _ => "" }
      mock.store(to, made.get("id"), action, file.toByteArray)
    }
  }

  // Answers a call of the way's. Any other is the mock's to answer.
  def answer(mock: BinaryMock, ctx: Context, fetchdef: JMap[String, Object], body: Array[Byte]): BinaryMock.Told = {
    val of = if (ctx.ctrl == null || ctx.ctrl.heard == null) null else ctx.ctrl.heard.of
    if (of == null) {
      ended(mock, ctx)
      return null
    }
    val upload = uploadOf(mock, ctx, of)
    if (upload == null) return new BinaryMock.Told(mock.respond(ctx, 404, null, JMap.of("statusText", "Not found")))
    of.role match {
      case "part" => part(mock, ctx, upload, fetchdef, body)
      case "complete" => new BinaryMock.Told(complete(mock, ctx, upload))
      case "held" =>
        val records = new ArrayList[Object]()
        upload.there.foreach(part => records.add(part.get("record")))
        new BinaryMock.Told(mock.respond(ctx, 200, records, null))
      case _ => null
    }
  }

  // The call with which the model gives an upload up is the caller's own.
  private def ended(mock: BinaryMock, ctx: Context): Unit = {
    val fact = factOf(ctx, ctx.op.entity)
    val abort = asMap(asMap(fact.get("session")).get("abort"))
    val action = asMap(Struct.getprop(ctx.point, "select", null)).get("$action")
    if (ctx.op.name == abort.get("op") && abort.get("entity") == null && action == abort.get("action")) {
      mock.parts.put(uploadKey(ctx.op.entity, Param.paramValue(ctx, ctx.point, idOf(fact, "name"))), null)
    }
  }

  // An upload begins with its record, which has what its operations take from it.
  def opened(mock: BinaryMock, ctx: Context, record: JMap[String, Object]): Unit = {
    val fact = factOf(ctx, ctx.op.entity)
    val session = asMap(fact.get("session"))
    if (BinarySessions.Parts != session.get("dialect") ||
        asMap(Struct.getprop(ctx.point, "select", null)).get("$action") != null) return
    mock.parts.remove(uploadKey(ctx.op.entity, record.get(idOf(fact, "field"))))
    for (role <- Seq("part", "complete", "abort", "held")) {
      fill(record, pathsIn(asMap(session.get(role)).get("fields")))
    }
    val size = asMap(session.get("size"))
    val most = size.get("max") match { case n: java.lang.Number => n.longValue; case _ => PartSize }
    size.get("part") match {
      case path: String => fill(record, pathsIn(path), java.lang.Long.valueOf(Math.min(most, PartSize)))
      case _ =>
    }
  }

  private def part(mock: BinaryMock, ctx: Context, upload: Parted, fetchdef: JMap[String, Object],
      body: Array[Byte]): BinaryMock.Told = {
    val stated = upload.op("part")
    val bytes = asMap(stated.get("bytes"))
    val link = "link" == bytes.get("kind")
    if (!link && body == null) return new BinaryMock.Told(null)
    val first = stated.get("first") match { case n: java.lang.Number => n.longValue; case _ => 1L }
    val number = first + upload.of.index
    val told = new LinkedHashMap[String, Object]()
    if (upload.op("complete").isEmpty && stated.get("entity") == null) told.putAll(asMap(Struct.clone(upload.record)))
    else told.put("id", Plain.wireText(upload.record.get("id")) + "-" + number)
    fill(told, pathsIn(upload.op("complete").get("item")))
    val record = new LinkedHashMap[String, Object]()
    record.put("number", java.lang.Long.valueOf(number))
    record.putAll(told)
    val part = new LinkedHashMap[String, Object]()
    part.put("record", record)
    upload.put(part)
    val field = bytes.get("field") match { case named: String => named; case _ => null }
    val headers = if (link) mock.linked(ctx, told) else keep(mock, upload, mock.sent(fetchdef, body, field))
    new BinaryMock.Told(mock.respond(ctx, 200, told, JMap.of("headers", headers)))
  }

  // Takes the bytes of a part at its link. Null where they are of no part.
  def takes(mock: BinaryMock, ctx: Context, sent: BinaryMock.Sent): JMap[String, Object] = {
    val of = if (ctx.ctrl == null || ctx.ctrl.heard == null) null else ctx.ctrl.heard.of
    if (of == null) return null
    val upload = uploadOf(mock, ctx, of)
    if (upload == null) JMap.of() else keep(mock, upload, sent)
  }

  private def complete(mock: BinaryMock, ctx: Context, upload: Parted): JMap[String, Object] = {
    val entity = upload.op("complete").get("entity") match { case named: String => named; case _ => null }
    val has = upload.there.size
    val count = upload.of.count
    val made = if (entity == null) upload.record else beside(mock, entity, upload.record)
    if (has < count || made == null) {
      return mock.respond(ctx, 400, null, JMap.of("statusText",
        if (has < count) "The upload has " + has + " of its " + count + " parts"
        else "The mock has no " + entity + " for the upload to go to"))
    }
    join(mock, upload)
    mock.parts.put(upload.at, null)
    mock.respond(ctx, 200, Struct.clone(made), null)
  }
}
