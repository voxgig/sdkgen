package SCALAPACKAGE.feature

import java.io.{ByteArrayInputStream, ByteArrayOutputStream, InputStream}
import java.net.{URI, URLDecoder}
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.{Base64, HashMap, HexFormat, LinkedHashMap, Locale, List => JList, Map => JMap}
import java.util.concurrent.ThreadLocalRandom
import java.util.function.Supplier
import SCALAPACKAGE.core.{BinaryMock, Context, FetcherFn, Helpers, Operation, ParamDef, Response, SdkClient}
import SCALAPACKAGE.utility.{Media, Param, Plain, Transfer}
import SCALAPACKAGE.utility.struct.Struct

// In-memory mock transport for offline testing. Serves entity fixtures
// (options.entity) through the normal pipeline, and optionally simulates
// network conditions via the `net` block.
class TestFeature extends BaseFeature("test", "0.0.1", true) with BinaryMock {

  import TestFeature.{LinkOrigin, Octets, SlotKey, StoredSlot}

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null
  // Requests at once share the records and the call count, under the lock.
  private val lock = new Object()
  private var netcalls: Int = 0

  // A slot's bytes, kept beside the records and never inside one.
  private val bytes = new LinkedHashMap[SlotKey, StoredSlot]()

  // An upload session's bytes as they come in, until the slot has the file.
  private final class HeldUpload {
    val data = new ByteArrayOutputStream()
    var size = 0L
    var complete = false
  }

  // By URL. Null where the session was ended.
  private val uploads = new HashMap[String, HeldUpload]()
  val parts: JMap[String, JList[JMap[String, Object]]] = new HashMap[String, JList[JMap[String, Object]]]()
  private val secret = mintId()
  private var entities: JMap[String, Object] = new LinkedHashMap[String, Object]()

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options

    val entity = Helpers.toMapAny(Struct.getprop(options, "entity"))

    this.client.mode = "test"

    bytes.synchronized(bytes.clear())
    uploads.clear()
    parts.clear()
    seedSlots(Struct.getprop(options, "binary"))

    // Ensure entity ids are correct.
    Struct.walk(entity, (key: String, valx: Object, parent: Object, path: java.util.List[String]) => {
      if (path != null && path.size() == 2 && valx.isInstanceOf[JMap[_, _]] && key != null) {
        val rec = valx.asInstanceOf[JMap[String, Object]]
        rec.put("id", key)
        val declared = declaredIdField(ctx.config, path.get(0))
        ownIdFields(ctx.config, path.get(0)).foreach { idField =>
          // A seed that says what its route's parameter holds keeps it.
          if (idField == declared || rec.get(idField) == null) rec.put(idField, key)
        }
      }
      valx
    })

    // The records are the feature's own copy: every request deep-copies the
    // client's options, from whatever thread makes it, so nothing may change
    // them after construction.
    val entities: JMap[String, Object] =
      if (entity == null) new LinkedHashMap[String, Object]() else Helpers.toMapAny(Struct.clone(entity))
    this.entities = entities

    val testFetcher: FetcherFn = (fctx, fullurl, fetchdef) => {
      val out = lock.synchronized(serve(fctx, entities, fullurl, fetchdef, null))
      if (out != null) out
      else {
        // A body is read only for a record that is there, and outside the lock,
        // as its source can make a request of its own; the answer then looks
        // the record up again.
        val body = TestFeature.bodyBytes(if (fetchdef == null) null else fetchdef.get("body"))
        lock.synchronized(serve(fctx, entities, fullurl, fetchdef, body))
      }
    }

    val net = Helpers.toMapAny(Struct.getprop(options, "net"))
    if (net == null) ctx.utility.fetcher = testFetcher
    else ctx.utility.fetcher = makeNetsim(net, testFetcher)
  }

  // The entity's declared identity field (`entity.id.field`), where it names
  // one other than the `id` every record already carries.
  private def declaredIdField(config: Object, entityName: String): String =
    Struct.getpath(config, java.util.List.of("entity", if (entityName == null) "" else entityName, "id", "field")) match {
      case s: String if s != "" && s != "id" => s
      case _ => null
    }

  // The keys besides `id` a record is found by: declared field, then route
  // parameter.
  private def ownIdFields(config: Object, entityName: String): Seq[String] =
    Seq(declaredIdField(config, entityName), TestFeature.routeIdField(config, entityName))
      .filter(field => field != null && field != "id").distinct

  // THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
  // `transform.res: `body.item`` describes an API that answers {"item": {...}}
  // and the response transform unwraps that key on the way back. Returning the
  // bare payload means the transform unwraps a property that is not there and
  // the caller gets nothing. Mirrors the go/ts/lua/php mocks.
  // The record the mock keeps: the request data without `$body`, which only the
  // wire carries, and `$action`. What the path names is the text it has there.
  private def record(ctx: Context): JMap[String, Object] = {
    if (ctx.reqdata == null) return null
    val out = new LinkedHashMap[String, Object](Helpers.toMapAny(Plain.bodyForm(ctx.reqdata)))
    for (param <- ParamDef.list(ctx.point) if out.get(param.name) != null) {
      out.put(param.name, Plain.sentForm(ctx.reqdata.get(param.name)))
    }
    out.remove("$body")
    out.remove("$action")
    out
  }

  // Merges what a call gives into a stored record. A list takes the stored one's
  // place, where struct's merge joins the two item by item.
  private def takeOver(held: Object, made: Object): Object = {
    clearLists(held, made)
    Struct.merge(Struct.jt(held, made))
  }

  private def clearLists(held: Object, made: Object): Unit =
    made.asInstanceOf[JMap[String, Object]].forEach { (key, value) =>
      (value, Struct.getprop(held, key, null)) match {
        case (_: JList[_], _: JList[_]) => Struct.setprop(held, key, new java.util.ArrayList[Object]())
        case (_: JMap[_, _], old: JMap[_, _]) => clearLists(old, value)
        case _ =>
      }
    }

  // The key a list's response transform
  // ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
  private def itemEnvelopeKey(restf: Object): String = restf match {
    case spec: JList[_] if 3 == spec.size && "`$EACH`" == spec.get(0) && "body" == spec.get(1) =>
      spec.get(2) match {
        case m: JMap[_, _] => m.get("`$MERGE`") match {
          case merge: String => "^`\\.([^.`$]+)`$".r.findFirstMatchIn(merge).map(_.group(1)).orNull
          case _ => null
        }
        case _ => null
      }
    case _ => null
  }

  private def envelope(ctx: Context, data: Object): Object = {
    if (data == null || ctx == null || ctx.point == null) return data
    val tm = Struct.getprop(ctx.point, "transform")
    val key = itemEnvelopeKey(Struct.getprop(tm, "res"))
    if (null != key && data.isInstanceOf[JList[_]]) {
      val items = new java.util.ArrayList[Object]()
      data.asInstanceOf[JList[Object]].forEach { item =>
        val wrapped = new LinkedHashMap[String, Object]()
        wrapped.put(key, item)
        items.add(wrapped)
      }
      return items
    }
    Struct.getprop(tm, "res") match {
      case spec: String =>
        // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
        // GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
        if (!spec.startsWith("`body.") || !spec.endsWith("`") || spec.length < 8) return data
        val inner = spec.substring(6, spec.length - 1)
        if (inner.isEmpty) return data
        var out: Object = data
        for (seg <- inner.split("\\.", -1).reverse) {
          val wrapped = new java.util.LinkedHashMap[String, Object]()
          wrapped.put(seg, out)
          out = wrapped
        }
        out
      case _ => data
    }
  }

  def respond(ctx: Context, status: Int, data: Object, extra: JMap[String, Object]): JMap[String, Object] = {
    val payload = envelope(ctx, data)
    val js: Supplier[Object] = () => payload
    val out = new LinkedHashMap[String, Object]()
    out.put("status", java.lang.Integer.valueOf(status))
    out.put("statusText", "OK")
    out.put("json", js)
    out.put("body", Transfer.StandIn)
    if (extra != null) out.putAll(extra)
    out
  }

  private def extra(key: String, v: Object): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    out.put(key, v)
    out
  }

  private def held(src: JMap[String, Object], key: String): Boolean = {
    val v = if (src == null) null else Struct.getprop(src, key, null)
    v != null && !("__UNDEFINED__" == v)
  }

  private def mintId(): String = {
    val r = ThreadLocalRandom.current()
    "%04x%04x%04x%04x".format(r.nextInt(0x10000), r.nextInt(0x10000), r.nextInt(0x10000), r.nextInt(0x10000))
  }

  // What an operation answers, with the links that its point hands out.
  private def answer(ctx: Context, data: Object): JMap[String, Object] = {
    val links = TestFeature.items(Struct.getprop(ctx.point, "links", null))
    respond(ctx, 200, data, if (links.isEmpty) null else extra("headers", linked(ctx, data)))
  }

  // Answers null where it needs the request's body and was not given it.
  private def serve(ctx: Context, entity: JMap[String, Object], url: String, fetchdef: JMap[String, Object],
      body: Array[Byte]): Object = {
    val transfer = Transfer.transferOf(ctx, fetchdef)
    if (url.startsWith(LinkOrigin) || (transfer != null && java.lang.Boolean.TRUE == transfer.get("leg"))) {
      return linkAnswer(ctx, url, fetchdef, body)
    }

    val op = ctx.op
    // A record created for an entity nothing seeded is kept for the next call.
    var entmap = Helpers.toMapAny(Struct.getprop(entity, op.entity))
    if (entmap == null) {
      entmap = new LinkedHashMap[String, Object]()
      entity.put(op.entity, entmap)
    }

    val far = partsFar(ctx)
    val told = if (far == null) null else far.answer(this, ctx, fetchdef, body)
    if (told != null) return told.answer

    val slotkind = TestFeature.slotKind(ctx.config, op.entity, ctx.point, op.name)
    if ("read" == slotkind || "write" == slotkind) return slotAnswer(ctx, op, entmap, fetchdef, slotkind, body)

    if ("load" == op.name) {
      val found = matching(ctx, op, entmap, ctx.reqmatch)
      val ent = Struct.getelem(found, java.lang.Integer.valueOf(0), null)
      if (ent == null) return respond(ctx, 404, null, extra("statusText", "Not found"))
      Struct.delprop(ent, "$KEY")
      answer(ctx, Struct.clone(ent))
    } else if ("list" == op.name) {
      val found = matching(ctx, op, entmap, ctx.reqmatch)
      if (found == null) return respond(ctx, 404, null, extra("statusText", "Not found"))
      val it = found.iterator()
      while (it.hasNext) Struct.delprop(it.next(), "$KEY")
      answer(ctx, Struct.clone(found))
    } else if ("update" == op.name || "patch" == op.name) {
      val found = matching(ctx, op, entmap, record(ctx))
      val ent = Struct.getelem(found, java.lang.Integer.valueOf(0), null)
      // update miss: 404, never another record
      if (ent == null) return respond(ctx, 404, null, extra("statusText", "Not found"))
      if ("parts" == slotkind && body == null) return null
      ent match { case _: JMap[_, _] if ctx.reqdata != null => takeOver(ent, record(ctx)); case _ => }
      Struct.delprop(ent, "$KEY")
      val out = Struct.clone(ent)
      if ("parts" == slotkind) partsAnswer(ctx, op.entity, Struct.getprop(ent, "id"), fetchdef, answer(ctx, out), body)
      else answer(ctx, out)
    } else if ("remove" == op.name) {
      val found = matching(ctx, op, entmap, ctx.reqmatch)
      val ent = Struct.getelem(found, java.lang.Integer.valueOf(0), null)
      // An action has an endpoint of its own, which leaves the record.
      ent match {
        case m: JMap[_, _] if !TestFeature.named(ctx.point) =>
          val id = Struct.getprop(m, "id", null)
          Struct.delprop(entmap, id)
        case _ =>
      }
      respond(ctx, 200, null, null)
    } else if ("create" == op.name) {
      if ("parts" == slotkind && body == null) return null
      buildArgs(ctx, op, ctx.reqdata)
      var id = Plain.sentForm(Param.paramValue(ctx, ctx.point, "id"))
      if (id == null) id = mintId()

      val stored = if (TestFeature.named(ctx.point)) Struct.getprop(entmap, id, null) else null
      val made = Struct.clone(record(ctx))
      val ent = stored match {
        case held: JMap[_, _] if made != null => takeOver(held, made)
        case _ => made
      }
      ent match {
        case entm0: JMap[_, _] =>
          val entm = entm0.asInstanceOf[JMap[String, Object]]
          entm.put("id", id)
          ownIdFields(ctx.config, op.entity).foreach { idField =>
            if (entm.get(idField) == null) entm.put(idField, id)
          }
          if (far != null) far.opened(this, ctx, entm)
          Struct.setprop(entmap, id, entm)
          Struct.delprop(entm, "$KEY")
          val out = Struct.clone(entm)
          if ("parts" == slotkind) partsAnswer(ctx, op.entity, id, fetchdef, answer(ctx, out), body)
          else answer(ctx, out)
        case _ => respond(ctx, 200, ent, null)
      }
    } else {
      respond(ctx, 404, null, extra("statusText", "Unknown operation"))
    }
  }


  // Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
  // A file at a URL that a caller gave is in none.
  def slots(): JMap[String, Object] = bytes.synchronized {
    val out = new LinkedHashMap[String, Object]()
    bytes.forEach { (key, stored) =>
      if (key.entity != null) {
        val ids = out.computeIfAbsent(key.entity, _ => new LinkedHashMap[String, Object]()).asInstanceOf[JMap[String, Object]]
        val slots = ids.computeIfAbsent(key.id, _ => new LinkedHashMap[String, Object]()).asInstanceOf[JMap[String, Object]]
        slots.put(key.slot, TestFeature.describe(stored))
      }
    }
    out
  }

  // `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`, where
  // content is a string (its UTF-8), bytes, or a list of byte values. The
  // entity's unnamed slot is seeded as `$body`. A seeded digest is answered
  // as given, so a test can serve one that does not match.
  def seedSlots(seeds: Object): Unit = Helpers.toMapAny(seeds) match {
    case null =>
    case entities => entities.forEach { (entity, ids) =>
      Helpers.toMapAny(ids) match {
        case null =>
        case idm => idm.forEach { (id, slots) =>
          Helpers.toMapAny(slots) match {
            case null =>
            case slotm => slotm.forEach { (slot, seed) =>
              val plain = Helpers.toMapAny(seed)
              val stored = new StoredSlot(
                TestFeature.seedBytes(if (plain != null) plain.get("data") else seed),
                if (plain != null && plain.get("type").isInstanceOf[String]) plain.get("type").asInstanceOf[String]
                else Octets)
              stored.untyped = !(plain != null && plain.get("type").isInstanceOf[String])
              if (plain != null && plain.get("digest").isInstanceOf[String]) stored.digest = plain.get("digest").asInstanceOf[String]
              bytes.synchronized(bytes.put(SlotKey(entity, id, if ("$body" == slot) "" else slot), stored))
            }
          }
        }
      }
    }
  }

  // The record a slot point names by its path parameters. A point with none
  // names the entity's one record: the first by key, where more are held.
  private def slotRecord(ctx: Context, op: Operation, entmap: JMap[String, Object]): Object = {
    val names = TestFeature.pathParams(ctx.point)
    val ent: Object = if (names.isEmpty) {
      val keys = Struct.keysof(entmap)
      if (keys.isEmpty) null else entmap.get(keys.get(0))
    } else {
      val args = new LinkedHashMap[String, Object]()
      names.foreach(name => args.put(name, Param.paramValue(ctx, ctx.point, name)))
      Struct.getelem(matching(ctx, op, entmap, args), java.lang.Integer.valueOf(0), null)
    }
    if (ent != null) Struct.delprop(ent, "$KEY")
    ent
  }

  private def slotAnswer(ctx: Context, op: Operation, entmap: JMap[String, Object],
      fetchdef: JMap[String, Object], way: String, data: Array[Byte]): Object = {
    val ent = slotRecord(ctx, op, entmap)
    if (ent == null) return respond(ctx, 404, null, extra("statusText", "Not found"))

    val slot = Struct.getpath(ctx.point, java.util.List.of("select", "$action")) match {
      case s: String => s
      case _ => ""
    }
    val key = SlotKey(op.entity, String.valueOf(Struct.getprop(ent, "id")), slot)
    val headers = if (fetchdef == null) null else fetchdef.get("headers")
    var stored = bytes.synchronized(bytes.get(key))

    if ("write" == way) {
      if (data == null) return null
      if (0 != TestFeature.precondition(stored, headers, false)) {
        return respond(ctx, 412, null, extra("statusText", "Precondition Failed"))
      }
      if (!TestFeature.digestHolds(TestFeature.header(headers, "repr-digest"), data)) {
        return respond(ctx, 400, null, extra("statusText", "Digest Mismatch"))
      }
      val ctype = TestFeature.header(headers, "content-type").trim
      stored = new StoredSlot(data, if (ctype.isEmpty) Octets else ctype)
      bytes.synchronized(bytes.put(key, stored))
      explainSlot(ctx, stored)
      val out = extra("headers", TestFeature.headerMap("etag" -> stored.tag))
      return respond(ctx, 200, Struct.clone(ent), out)
    }

    if (stored == null) respond(ctx, 404, null, extra("statusText", "Not found"))
    else readAnswer(ctx, stored, headers, Struct.getpath(ctx.point, java.util.List.of("response", "media")))
  }

  // A stored slot, whole or a range of it, as the request's conditions ask.
  private def readAnswer(ctx: Context, stored: StoredSlot, headers: Object, media: Object): JMap[String, Object] = {
    explainSlot(ctx, stored)

    val size = stored.data.length
    val tags = Seq("etag" -> stored.tag, "accept-ranges" -> "bytes", "repr-digest" -> stored.reprDigest)
    val mediaType = media match {
      case m: String if stored.untyped => m
      case _ => stored.mediaType
    }

    TestFeature.precondition(stored, headers, true) match {
      case 412 => return TestFeature.bytesAnswer(412, "Precondition Failed", Nil, null)
      case 304 => return TestFeature.bytesAnswer(304, "Not Modified", Seq("etag" -> stored.tag), null)
      case _ =>
    }

    val ifRange = TestFeature.header(headers, "if-range").trim
    val range = if (ifRange.isEmpty || ifRange == stored.tag)
      TestFeature.rangeOf(TestFeature.header(headers, "range"), size) else null

    range match {
      case TestFeature.NoRange =>
        TestFeature.bytesAnswer(416, "Range Not Satisfiable", Seq("content-range" -> ("bytes */" + size)), null)
      case (start: Int, end: Int) =>
        TestFeature.bytesAnswer(206, "Partial Content", tags ++ Seq("content-type" -> mediaType,
          "content-length" -> String.valueOf(end - start + 1),
          "content-range" -> ("bytes " + start + "-" + end + "/" + size)),
          java.util.Arrays.copyOfRange(stored.data, start, end + 1))
      case _ =>
        TestFeature.bytesAnswer(200, "OK", tags ++ Seq("content-type" -> mediaType,
          "content-length" -> String.valueOf(size)), stored.data)
    }
  }

  // The far end of uploads in parts, where this SDK has their plugin.
  private def partsFar(ctx: Context): BinaryMock.PartsFar =
    if (ctx.client == null || ctx.client.binaryFeature == null) null else ctx.client.binaryFeature.parts()

  def records(entity: String): JMap[String, Object] = Helpers.toMapAny(Struct.getprop(entities, entity, null)) match {
    case null => new LinkedHashMap[String, Object]()
    case held => held
  }

  def store(entity: String, id: Object, slot: String, data: Array[Byte]): Unit = {
    val stored = new StoredSlot(data, Octets)
    stored.untyped = true
    bytes.synchronized(bytes.put(SlotKey(entity, String.valueOf(id), slot), stored))
  }

  // Puts a link into the record, or its headers, for each slot the point names,
  // and with one to write by what its form and its completion take. An action's
  // is always new. Any other record keeps the one it states, and has none for
  // a slot that holds nothing to read.
  def linked(ctx: Context, answer: Object): JMap[String, Object] = {
    val headers = new LinkedHashMap[String, Object]()
    val feature = if (ctx.client == null) null else ctx.client.binaryFeature
    val records = answer match { case l: JList[_] => TestFeature.items(l); case one => Seq(one) }
    for (record <- records; link <- TestFeature.items(Struct.getprop(ctx.point, "links", null))) {
      val fact = Helpers.toMapAny(link)
      val url = String.valueOf(fact.get("url"))
      val session = fact.get("session")
      val write = "write" == fact.get("dir")
      val key = SlotKey(ctx.op.entity, String.valueOf(Struct.getprop(record, "id", null)), String.valueOf(fact.get("slot")))
      val spoken = session == null || (write && feature != null && feature.spoken(session) != null)
      def holds: Boolean = write || bytes.synchronized(bytes.containsKey(key))
      if (spoken && (TestFeature.named(ctx.point) || (lacks(record, url) && holds))) {
        val at = System.currentTimeMillis() + TestFeature.LinkLasts
        put(record, headers, url, minted(key, String.valueOf(if (session == null) fact.get("dir") else session), at,
          if (session == null) "" else mintId()))
        fact.get("expires") match {
          case path: String => put(record, headers, path, endStated(path, typeOf(ctx, path), at))
          case _ =>
        }
        fact.get("fields") match {
          case path: String => put(record, headers, path, Struct.jm("key", mintId()))
          case _ =>
        }
        val taken = Helpers.toMapAny(Struct.getpath(fact, java.util.List.of("complete", "fields")))
        if (taken != null) taken.values.forEach(path =>
          if (lacks(record, path)) put(record, headers, String.valueOf(path), mintId()))
      }
    }
    headers
  }

  private def lacks(record: Object, path: Object): Boolean = {
    val held = Struct.getpath(record, path)
    held == null || (held eq Struct.UNDEF)
  }

  private def put(record: Object, headers: JMap[String, Object], path: String, value: Object): Unit =
    if (path.startsWith("header:")) headers.put(path.substring(7).toLowerCase(Locale.ROOT), String.valueOf(value))
    else Struct.setpath(record, path, value)

  private def typeOf(ctx: Context, name: String): Object =
    TestFeature.items(Struct.getpath(ctx.config, java.util.List.of("entity", ctx.op.entity, "fields")))
      .find(field => name == Struct.getprop(field, "name", null)).map(Struct.getprop(_, "type", null)).orNull

  // When a link ends, as an answer states it there: how many seconds are left
  // where the name says so, else a time, as a number where the field holds one.
  private def endStated(path: String, kind: Object, at: Long): Object =
    if (TestFeature.Lasting.findFirstIn(path).nonEmpty) {
      java.lang.Long.valueOf((at - System.currentTimeMillis() + 999) / 1000)
    }
    else if (TestFeature.Numeric.findFirstIn(String.valueOf(kind)).nonEmpty) java.lang.Long.valueOf(at / 1000)
    else Media.timeText(at)

  // The link to a slot, for a direction or a kind of upload session, until a
  // time: signed, as storage signs one. Each session has a name of its own.
  private def minted(key: SlotKey, use: String, at: Long, upload: String): String = {
    val path = Seq(key.entity, key.id, key.slot).map(one => "/" + Struct.escurl(one)).mkString
    val sum = TestFeature.sha256(Seq(secret, use, path, at, upload).mkString(" ").getBytes(StandardCharsets.UTF_8))
    LinkOrigin + path + "?" + (if (upload.isEmpty) "" else "upload=" + upload + "&") +
      "expires=" + at + "&signature=" + HexFormat.of().formatHex(sum, 0, 16)
  }

  // The slot that a link of the mock's names.
  private def slotAt(url: URI): SlotKey = {
    val names = url.getRawPath.split("/", -1).toSeq.drop(1)
      .map(one => URLDecoder.decode(one.replace("+", "%2B"), StandardCharsets.UTF_8))
    if (3 == names.size) SlotKey(names(0), names(1), names(2)) else SlotKey("", "", "")
  }

  private def asked(url: URI, name: String): String =
    String.valueOf(url.getRawQuery).split("&").find(_.startsWith(name + "=")).map(_.substring(name.length + 1)).getOrElse("")

  private def endOf(url: URI): Long = asked(url, "expires").toLongOption.getOrElse(0L)

  // What storage beside the API answers at a link: a minted one for the slot
  // it was signed for, one that an answer held for the slot of its call, and
  // one that the caller gave for what was put there.
  private def linkAnswer(ctx: Context, url: String, fetchdef: JMap[String, Object], body: Array[Byte]): Object = {
    val transfer = Transfer.transferOf(ctx, fetchdef)
    val fact = if (transfer == null) null else transfer.get("link")
    val session = Struct.getprop(fact, "session", null)
    val writes = "GET" != String.valueOf(Struct.getprop(fetchdef, "method", "GET"))
    if (session != null) {
      val size = transfer.get("size") match { case n: java.lang.Number => n.longValue; case _ => -1L }
      return sessionAnswer(ctx, url, fetchdef, session, size, body)
    }
    val data = if (ctx.result == null || ctx.result.resdata == null) ctx.data else ctx.result.resdata
    var key = if (ctx.entity == null) SlotKey(null, url, null)
      else SlotKey(ctx.op.entity, String.valueOf(Struct.getprop(data, "id", null)), String.valueOf(Struct.getprop(fact, "slot", "")))
    if (url.startsWith(LinkOrigin)) {
      val at = URI.create(url)
      key = slotAt(at)
      if (url != minted(key, if (writes) "write" else "read", endOf(at), "")) {
        return textAnswer(403, "Forbidden", "The signature does not match.")
      }
      if (endOf(at) <= System.currentTimeMillis()) return textAnswer(403, "Forbidden", "The link has expired.")
    }
    if (writes) {
      val field = Struct.getpath(fact, java.util.List.of("send", "file")) match { case s: String => s; case _ => null }
      return if (body == null) null else linkTakes(ctx, key, field, fetchdef, body)
    }
    val stored = bytes.synchronized(bytes.get(key))
    if (stored == null) textAnswer(404, "Not found", "The link names no file.")
    else readAnswer(ctx, stored, Struct.getprop(fetchdef, "headers", null), Struct.getprop(fact, "media", null))
  }

  // What the far end of an upload session answers, at a URL that the mock handed
  // out for one: the plugin of its dialect reads the request and words the answer.
  // The slot gets its file once the whole size is here.
  private def sessionAnswer(ctx: Context, url: String, fetchdef: JMap[String, Object], dialect: Object,
      size: Long, body: Array[Byte]): Object = {
    val far = ctx.client.binaryFeature.spoken(dialect)
    val at = URI.create(url)
    val named = asked(at, "upload")
    val upload = if (uploads.containsKey(url)) uploads.get(url) else new HeldUpload()
    if (upload == null || named.isEmpty || !url.startsWith(LinkOrigin) || endOf(at) <= System.currentTimeMillis() ||
        url != minted(slotAt(at), String.valueOf(dialect), endOf(at), named)) {
      return textAnswer(404, "Not found", "The URL names no upload session.")
    }

    val sent = new LinkedHashMap[String, String]()
    Helpers.toMapAny(fetchdef.get("headers")).forEach((name, value) =>
      sent.put(name.toLowerCase(Locale.ROOT), String.valueOf(value)))
    val asking = far.farAsked(String.valueOf(fetchdef.get("method")), sent)
    val append = "append" == asking.phase
    if (append && !upload.complete && body == null) return null
    uploads.put(url, if ("abandon" == asking.phase) null else upload)
    if (append && !upload.complete) {
      if (asking.offset != upload.size) {
        return textAnswer(409, "Conflict", "The session holds " + upload.size + " bytes.")
      }
      upload.data.writeBytes(body)
      upload.size += body.length
    }
    val key = slotAt(at)
    if (!upload.complete && size == upload.size && (append || !far.signals)) {
      upload.complete = true
      store(key.entity, key.id, key.slot, upload.data.toByteArray)
      upload.data.reset()
    }

    val answer = far.farAnswer(new BinaryMock.Held(asking.phase, upload.size, size, upload.complete,
      Media.timeText(endOf(at)), Struct.clone(records(key.entity).get(key.id))))
    val headers = (if (answer.json == null) Nil else Seq("content-type" -> "application/json")) ++
      answer.headers.keySet.toArray(new Array[String](0)).toSeq.map(name => name -> String.valueOf(answer.headers.get(name)))
    val text = if (answer.json == null) null else Struct.jsonify(answer.json).getBytes(StandardCharsets.UTF_8)
    val out = TestFeature.bytesAnswer(answer.status, "", headers, text)
    val js: Supplier[Object] = () => answer.json
    out.put("json", js)
    out
  }

  private def textAnswer(status: Int, statusText: String, text: String): JMap[String, Object] =
    TestFeature.bytesAnswer(status, statusText, Seq("content-type" -> "text/plain"), text.getBytes(StandardCharsets.UTF_8))

  // The file that a write carries: its body, or that part of a form.
  def sent(fetchdef: JMap[String, Object], body: Array[Byte], field: String): BinaryMock.Sent = {
    val kind = TestFeature.header(Struct.getprop(fetchdef, "headers", null), "content-type")
    val data = if (body == null) Array.emptyByteArray else body
    val name = if (field == null || field.isEmpty) "file" else field
    val file = if (!kind.toLowerCase(Locale.ROOT).startsWith("multipart/form-data")) {
      new StoredSlot(data, if (kind.isEmpty) Octets else kind)
    }
    else {
      val parts = TestFeature.multipartParts(data, kind)
      if (parts == null) null else parts.collectFirst { case (`name`, ptype, held) => new StoredSlot(held, ptype) }.orNull
    }
    if (file == null) null else new BinaryMock.Sent(file.data, file.mediaType, file.tag)
  }

  // Keeps the file that a write at a link carries, or the part of one.
  private def linkTakes(ctx: Context, key: SlotKey, field: String, fetchdef: JMap[String, Object],
      body: Array[Byte]): JMap[String, Object] = {
    val file = sent(fetchdef, body, field)
    if (file == null) return textAnswer(400, "Bad Request", "The form holds no file.")
    val far = partsFar(ctx)
    val taken = if (far == null) null else far.takes(this, ctx, file)
    if (taken == null) bytes.synchronized(bytes.put(key, new StoredSlot(file.data, file.mediaType)))
    val out = TestFeature.bytesAnswer(200, "OK", Seq("etag" -> file.etag), null)
    if (taken != null) Helpers.toMapAny(out.get("headers")).putAll(taken)
    out
  }

  // A multipart write fills a slot per binary field, named for the field.
  private def partsAnswer(ctx: Context, entity: String, id: Object, fetchdef: JMap[String, Object],
      answer: => Object, body: Array[Byte]): Object = {
    val binary = Struct.getpath(ctx.point, java.util.List.of("body", "fields")) match {
      case l: JList[_] => l.toArray.toSeq.collect {
        case f: JMap[_, _] if java.lang.Boolean.TRUE == f.get("binary") => String.valueOf(f.get("name"))
      }
      case _ => Nil
    }
    val headers = if (fetchdef == null) null else fetchdef.get("headers")
    val parts = TestFeature.multipartParts(body, TestFeature.header(headers, "content-type"))
    if (parts == null) return respond(ctx, 400, null, extra("statusText", "Bad Request"))
    for ((name, ptype, data) <- parts if binary.contains(name)) {
      bytes.synchronized(bytes.put(SlotKey(entity, String.valueOf(id), name), new StoredSlot(data, ptype)))
    }
    answer
  }

  private def explainSlot(ctx: Context, stored: StoredSlot): Unit = {
    if (ctx.ctrl == null || ctx.ctrl.explain == null) return
    val test = Helpers.toMapAny(ctx.ctrl.explain.get("test")) match {
      case null => new LinkedHashMap[String, Object]()
      case m => new LinkedHashMap[String, Object](m)
    }
    test.put("slot", TestFeature.describe(stored))
    ctx.ctrl.explain.put("test", test)
  }

  private def makeNetsim(net: JMap[String, Object], inner: FetcherFn): FetcherFn = {
    this.netcalls = 0
    val faults = SCALAPACKAGE.utility.Transfer.bodyFaults(net.get("body"),
      ms => FeatureOptions.fwait(net, null, ms))
    (ctx, url, fetchdef) => {
      val call = lock.synchronized {
        this.netcalls += 1
        this.netcalls
      }

      if (FeatureOptions.foptBool(net, "offline", false)) {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        throw ctx.makeError("netsim_offline", "Simulated network offline (URL was: \"" + url + "\")")
      }
      if (call <= FeatureOptions.foptInt(net, "errorTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        throw ctx.makeError("netsim_conn", "Simulated connection error (call " + call + ")")
      }
      if (call <= FeatureOptions.foptInt(net, "failTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        val status = FeatureOptions.foptInt(net, "failStatus", 503)
        val js: Supplier[Object] = () => null
        val out = new LinkedHashMap[String, Object]()
        out.put("status", java.lang.Integer.valueOf(status))
        out.put("statusText", "Simulated Failure")
        out.put("body", Transfer.StandIn)
        out.put("json", js)
        out.put("headers", new LinkedHashMap[String, Object]())
        out
      } else {
        netSleep(ctx, fetchdef, net, pickLatency(net))
        faults(ctx, inner(ctx, url, fetchdef), fetchdef)
      }
    }
  }

  private def pickLatency(net: JMap[String, Object]): Int = {
    net.get("latency") match {
      case null => 0
      case lm0: JMap[_, _] =>
        val lm = lm0.asInstanceOf[JMap[String, Object]]
        val min = FeatureOptions.foptInt(lm, "min", 0)
        val max = FeatureOptions.foptInt(lm, "max", min)
        if (max <= min) min else min + ((max - min) >> 1)
      case _ =>
        val fixed = FeatureOptions.foptInt(net, "latency", 0)
        if (fixed < 0) 0 else fixed
    }
  }

  private def netSleep(ctx: Context, fetchdef: JMap[String, Object], net: JMap[String, Object], ms: Int): Unit = {
    if (FeatureOptions.fwait(net, fetchdef, ms)) {
      throw ctx.makeError("request_aborted", "request aborted")
    }
  }

  // The stored records a call means. The route it took may ask for more than
  // the one buildArgs reads, or take it from the entity. Most seeds name no
  // parent, so that rules out only a record that holds another value.
  private def matching(ctx: Context, op: Operation, entmap: JMap[String, Object],
      args: JMap[String, Object]): JList[Object] = {
    val found = Struct.select(entmap, buildArgs(ctx, op, args))
    if (found == null || ctx.point == null || TestFeature.named(ctx.point)) return found

    val needs: List[(String, String)] = List("params", "query").flatMap { kind =>
      Struct.getpath(ctx.point, java.util.List.of("args", kind)) match {
        case list: JList[_] => list.toArray().toList.flatMap { arg =>
          val name = String.valueOf(Struct.getprop(arg, "name", null))
          val value =
            if (kind == "query") Struct.getprop(args, name, null) else Param.paramValue(ctx, ctx.point, name)
          val reqd = java.lang.Boolean.TRUE == Struct.getprop(arg, "reqd", null)
          if (reqd && name != "id" && value != null) List((name, Plain.wireText(value))) else Nil
        }
        case _ => Nil
      }
    }

    val idfrom = Struct.getpath(ctx.config, java.util.List.of("entity", op.entity, "id", "from"))
    val out = Struct.jt()
    found.forEach { ent =>
      if (needs.forall { case (name, value) => holds(ent, name, Struct.getprop(idfrom, name, null), value) }) {
        out.add(ent)
      }
    }
    out
  }

  private def holds(ent: Object, name: String, from: Object, value: String): Boolean = {
    val nested = from match {
      case path: String => Struct.getpath(ent, path)
      case _ => null
    }
    val texts = List(Struct.getprop(ent, name, null), nested)
      .filter(one => one != null && !(one eq Struct.UNDEF) && !Struct.isnode(one))
      .map(one => Plain.wireText(one))
    texts.isEmpty || texts.contains(value)
  }

  // An id is compared as text: the call or the record may hold it as a number.
  private def idForms(value: Object): List[Object] = {
    val text = Plain.wireText(value)
    if (text.matches("[0-9]+")) List(Struct.jm("`$LIKE`", "^" + text + "$"))
    else if (value.isInstanceOf[Number]) List(value, text)
    else List(Plain.sentForm(value))
  }

  private def buildArgs(ctx: Context, op: Operation, args: JMap[String, Object]): Object = {
    val opname = op.name

    val point = TestFeature.ownPoint(Struct.getpath(ctx.config,
      java.util.List.of("entity", if (ctx.entity == null) "" else ctx.entity.getName(), "op", opname, "points")))

    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    val compared = "id" +: point.toSeq.flatMap(own => Seq("params", "query").flatMap(TestFeature.reqdNames(own, _)))

    val qand = Struct.jt()
    val q = Struct.jm("`$AND`", qand)

    val entityName = if (ctx.entity == null) "" else ctx.entity.getName()
    val idfrom = Struct.getpath(ctx.config, java.util.List.of("entity", entityName, "id", "from"))

    val names = new java.util.ArrayList[String]()
    if (args != null) names.addAll(Struct.keysof(args))

    // With no id in the call, the entity's held id (or composite parts) stands in.
    if (args == null || args.get("id") == null) {
      val parts: JList[Object] = Struct.getpath(ctx.config, java.util.List.of("entity", entityName, "id", "parts")) match {
        case l: JList[?] => l.asInstanceOf[JList[Object]]
        case _ => if ("list" == opname) java.util.List.of() else java.util.List.of("id")
      }
      val pit = parts.iterator()
      while (pit.hasNext) {
        val pname = String.valueOf(pit.next())
        if (!names.contains(pname) && (held(ctx.matchData, pname) || held(ctx.data, pname))) names.add(pname)
      }
    }

    val kit = names.iterator()
    while (kit.hasNext) {
      val key = kit.next()
      if (compared.contains(key)) {
        val v = Param.paramValue(ctx, ctx.point, key)
        val ka = Struct.getprop(op.alias, key)

        val qor = Struct.jt()
        for (form <- idForms(v)) {
          qor.add(Struct.jm(key, form))
          ka match { case s: String => qor.add(Struct.jm(s, form)); case _ => }

          // An alternative, never a replacement: a seed keeping the parameter
          // flat is still found.
          Struct.getprop(idfrom, key) match {
            case kf: String if kf != key =>
              qor.add(kf.split("\\.").foldRight(form)((seg, acc) => Struct.jm(seg, acc)))
            case _ =>
          }
        }

        qand.add(Struct.jm("`$OR`", qor))
      }
    }

    if (ctx.ctrl.explain != null) ctx.ctrl.explain.put("test", Struct.jm("query", q))

    q
  }
}

object TestFeature {

  val Chunk: Int = 65536

  // Where the links that the mock hands out point, and how long one lasts.
  private val LinkOrigin = "https://files.test.invalid"
  private val LinkLasts = 3600000L

  private val Octets = "application/octet-stream"

  private val Lasting = "(?i)(?:in|seconds|ttl)$".r
  private val Numeric = "NUMBER|INTEGER".r

  // Where a file is kept. One at a URL that a caller gave has that URL as its
  // `id`, and no entity.
  private final case class SlotKey(entity: String, id: String, slot: String)

  private def sha256(data: Array[Byte]): Array[Byte] = MessageDigest.getInstance("SHA-256").digest(data)

  // A range that cannot be satisfied: answered 416.
  val NoRange: String = "none"

  // A slot's bytes, its type, and validators made from the bytes on first use.
  final class StoredSlot(val data: Array[Byte], val mediaType: String) {
    var etag: String = null
    var digest: String = null
    // Seeded with no type: answered as the type the point declares.
    var untyped: Boolean = false

    def tag: String = synchronized {
      if (etag == null) etag = "\"" + HexFormat.of().formatHex(sha256(data), 0, 16) + "\""
      etag
    }

    def reprDigest: String = synchronized {
      if (digest == null) digest = "sha-256=:" + Base64.getEncoder.encodeToString(sha256(data)) + ":"
      digest
    }
  }

  def describe(stored: StoredSlot): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    out.put("size", java.lang.Integer.valueOf(stored.data.length))
    out.put("type", stored.mediaType)
    out.put("etag", stored.tag)
    out
  }

  private def rawBinary(part: Object): Boolean =
    "raw" == Struct.getprop(part, "kind") && java.lang.Boolean.TRUE == Struct.getprop(part, "binary")

  def named(point: Object): Boolean =
    Struct.getprop(Struct.getprop(point, "select", null), "$action", null) match {
      case null => false
      case v => "__UNDEFINED__" != v
    }

  private def unnamedRead(config: Object, entityName: String): Boolean =
    Struct.getpath(config, java.util.List.of("entity", if (entityName == null) "" else entityName, "op", "load",
        "points")) match {
      case l: JList[_] => l.toArray.exists(p => rawBinary(Struct.getprop(p, "response")) && !named(p))
      case _ => false
    }

  // What a point moves: bytes out of a slot, bytes into one, or a multipart
  // body whose binary fields each fill a slot. An unnamed raw binary write is
  // a slot's only beside an unnamed read; otherwise it is the operation's body.
  def slotKind(config: Object, entityName: String, point: Object, opname: String): String = {
    val writes = "create" == opname || "update" == opname || "patch" == opname
    val response = Struct.getprop(point, "response")
    val body = Struct.getprop(point, "body")
    if ("load" == opname && rawBinary(response)) "read"
    else if (writes && rawBinary(body)) (if (named(point) || unnamedRead(config, entityName)) "write" else null)
    else if (writes && "multipart" == Struct.getprop(body, "kind") && (Struct.getprop(body, "fields") match {
      case l: JList[_] => l.toArray.exists(f => java.lang.Boolean.TRUE == Struct.getprop(f, "binary"))
      case _ => false
    })) "parts"
    else null
  }

  def pathParams(point: Object): Seq[String] = Struct.getprop(point, "parts") match {
    case l: JList[_] => l.toArray.toSeq.collect {
      case s: String if s.startsWith("{") && s.endsWith("}") && 2 < s.length => s.substring(1, s.length - 1)
    }
    case _ => Nil
  }

  private def items(value: Object): Seq[Object] = value match {
    case l: JList[_] => l.asInstanceOf[JList[Object]].toArray.toSeq
    case _ => Nil
  }

  private def terminal(point: Object): Boolean = items(Struct.getprop(point, "parts")).lastOption match {
    case Some(s: String) => s.startsWith("{")
    case _ => false
  }

  // The entity's own endpoint, not a cross-reference from another resource
  // that also returns it, by the rule makePoint falls back to: one that no
  // action names, then a terminal `{id}`, which marks a record route, then the
  // shallower path.
  def ownPoint(points: Object): Option[Object] = {
    val all = items(points)
    val plain = all.filter(p => !named(p))
    (if (plain.isEmpty) all else plain)
      .minByOption(p => (if (terminal(p)) 0 else 1, items(Struct.getprop(p, "parts")).size))
  }

  def reqdNames(point: Object, kind: String): Seq[String] =
    items(Struct.getpath(point, java.util.List.of("args", kind)))
      .filter(arg => java.lang.Boolean.TRUE == Struct.getprop(arg, "reqd"))
      .map(arg => String.valueOf(Struct.getprop(arg, "name")))

  // The parameter the entity's own route ends in, else the one query parameter
  // it requires. A route that ends in a literal gives its last parameter, where
  // no operation has a better answer.
  def routeIdField(config: Object, entityName: String): String = {
    val routes = Seq("load", "remove", "update", "patch").flatMap { opname =>
      ownPoint(Struct.getpath(config, java.util.List.of("entity",
        if (entityName == null) "" else entityName, "op", opname, "points")))
    }
    val own = routes.flatMap { point =>
      val reqd = reqdNames(point, "query")
      if (terminal(point) && pathParams(point).nonEmpty) pathParams(point).lastOption
      else if (1 == reqd.size) reqd.headOption
      else None
    }
    own.headOption.orElse(routes.flatMap(point => pathParams(point).lastOption).headOption).getOrElse("id")
  }

  def seedBytes(value: Object): Array[Byte] = value match {
    case s: String => s.getBytes(StandardCharsets.UTF_8)
    case b: Array[Byte] => b.clone()
    case l: JList[_] => l.toArray.map {
      case n: java.lang.Number => n.intValue.toByte
      case _ => 0.toByte
    }
    case _ => Array.emptyByteArray
  }

  // The whole request body as bytes, copied: the caller keeps its own buffer.
  def bodyBytes(body: Object): Array[Byte] = body match {
    case null => Array.emptyByteArray
    case b: Array[Byte] => b.clone()
    case s: String => s.getBytes(StandardCharsets.UTF_8)
    case in: InputStream => try in.readAllBytes() finally in.close()
    case other => String.valueOf(other).getBytes(StandardCharsets.UTF_8)
  }

  def header(headers: Object, name: String): String = Response.headerValue(headers, name)

  def headerMap(kv: (String, String)*): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    kv.foreach { case (k, v) => out.put(k, v) }
    out
  }

  // The parts of a multipart body: name, the declared content type, the bytes.
  def multipartParts(bytes: Array[Byte], ctype: String): Seq[(String, String, Array[Byte])] = {
    val boundary = "(?i)boundary=(?:\"([^\"]+)\"|([^;\\s]+))".r.findFirstMatchIn(ctype) match {
      case Some(m) => if (m.group(1) != null) m.group(1) else m.group(2)
      case None => return null
    }
    val delim = "--" + boundary
    val text = new String(bytes, StandardCharsets.ISO_8859_1)
    val parts = scala.collection.mutable.ArrayBuffer[(String, String, Array[Byte])]()
    var at = text.indexOf(delim)
    while (0 <= at) {
      val start = at + delim.length
      if (text.startsWith("--", start)) return parts.toSeq
      val next = text.indexOf("\r\n" + delim, start)
      if (next < 0) return null
      val part = text.substring(start + 2, next)
      val split = part.indexOf("\r\n\r\n")
      if (split < 0) return null
      val head = part.substring(0, split)
      "(?im)^content-disposition:[^\r\n]*;\\s*name=\"([^\"]*)\"".r.findFirstMatchIn(head).foreach { m =>
        val ptype = "(?im)^content-type:\\s*([^\r\n]*)$".r.findFirstMatchIn(head).map(_.group(1).trim)
          .filter(_.nonEmpty).getOrElse(Octets)
        val from = start + 2 + split + 4
        parts += ((m.group(1), ptype, java.util.Arrays.copyOfRange(bytes, from, next)))
      }
      at = next + 2
    }
    null
  }

  private def etagList(header: String): Seq[String] = header.split(",").toSeq.map(_.trim).filter(_.nonEmpty)

  private def weakEq(a: String, b: String): Boolean = a.stripPrefix("W/") == b.stripPrefix("W/")

  // The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), else 0.
  def precondition(stored: StoredSlot, headers: Object, read: Boolean): Int = {
    val ifMatch = header(headers, "if-match").trim
    if (ifMatch.nonEmpty && (stored == null || ("*" != ifMatch && !etagList(ifMatch).contains(stored.tag)))) {
      return 412
    }
    val ifNone = header(headers, "if-none-match").trim
    if (ifNone.nonEmpty && stored != null && ("*" == ifNone || etagList(ifNone).exists(t => weakEq(t, stored.tag)))) {
      return if (read) 304 else 412
    }
    0
  }

  // One range of `bytes=a-b`, `bytes=a-` or `bytes=-n` as (start, end);
  // NoRange for one that cannot be met; null where the whole answers.
  def rangeOf(header: String, size: Int): Object = {
    val m = "(?i)^\\s*bytes\\s*=\\s*(\\d*)\\s*-\\s*(\\d*)\\s*$".r.findFirstMatchIn(header).orNull
    if (m == null || (m.group(1).isEmpty && m.group(2).isEmpty)) return null
    if (m.group(1).isEmpty) {
      val last = BigInt(m.group(2))
      return if (0 == last || 0 == size) NoRange else ((size - last.min(size).toInt).max(0), size - 1)
    }
    val start = BigInt(m.group(1))
    if (size <= start) return NoRange
    val end = if (m.group(2).isEmpty) BigInt(size - 1) else BigInt(m.group(2))
    if (end < start) null else (start.toInt, end.min(size - 1).toInt)
  }

  // An upload's `Repr-Digest` in SHA-256 or SHA-512, where it sends one, must
  // match what arrived.
  def digestHolds(header: String, data: Array[Byte]): Boolean = {
    for ((label, algo) <- Seq("sha-256" -> "SHA-256", "sha-512" -> "SHA-512")) {
      ("(?i)(?:^|,)\\s*" + label + "\\s*=\\s*:([^:]*):").r.findFirstMatchIn(header) match {
        case Some(m) =>
          return m.group(1) == Base64.getEncoder.encodeToString(MessageDigest.getInstance(algo).digest(data))
        case None =>
      }
    }
    true
  }

  // An answer of bytes, as a transport that streams gives one.
  def bytesAnswer(status: Int, statusText: String, headers: Seq[(String, String)], data: Array[Byte]): JMap[String, Object] = {
    val js: Supplier[Object] = () => null
    val out = new LinkedHashMap[String, Object]()
    out.put("status", java.lang.Integer.valueOf(status))
    out.put("statusText", statusText)
    out.put("headers", headerMap(headers*))
    out.put("json", js)
    if (data != null) {
      val stream = new ByteArrayInputStream(data)
      out.put("body", stream)
      out.put("stream", stream)
    }
    out
  }
}
