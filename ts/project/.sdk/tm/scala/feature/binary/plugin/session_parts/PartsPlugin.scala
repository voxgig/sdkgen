package SCALAPACKAGE.feature.binary

import java.io.{IOException, UncheckedIOException}
import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.regex.Matcher
import scala.annotation.tailrec
import scala.collection.mutable
import scala.jdk.CollectionConverters._
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.{BinaryChecksum, BinaryDigestPlugin, BinaryHasher, BinaryIndirectPlugin}
import SCALAPACKAGE.feature.{BinaryPartsPlugin, BinaryPartsResumed, BinaryPartsToken, BinarySending}
import SCALAPACKAGE.utility.{Media, OptionUtility, Param, Plain, Transfer}
import SCALAPACKAGE.utility.struct.Struct

// The binary feature's session-parts plugin: an entity whose upload goes in
// parts. Each append is one part, run as an operation of its own, and the last
// is followed by the operation that completes the file.
object PartsPlugin extends BinaryPartsPlugin {

  import BinarySessions.{asList, asMap, wholeOf}

  val name: String = BinarySessions.PartsPlugin

  val far: BinaryMock.PartsFar = PartsFar

  private[binary] val MaxBuffer = 16777216L

  // What one array can hold, whatever the option says.
  private[binary] val ArrayMax = Int.MaxValue - 8L

  // The answers after which the same request can succeed, beside a 5xx and none.
  private val Passing = Seq(408, 425, 429)

  // The refusals of a completion that no list of parts explains.
  private[binary] val Unexplained = Seq(401, 403, 404, 410)

  private[binary] val Writes = Seq("create", "update", "patch")

  private val Hashes = Seq("md5", "sha1", "sha256", "sha512")

  // The values that the model names in braces. One alone is sent as the number it is.
  private val Braces = "\\{(\\w+)(:hex)?\\}".r
  private val Lone = "\\{(number|offset|size)\\}".r

  private[binary] val Arguments = Seq("params", "query", "header", "cookie")

  // One operation of a session, as the generated config resolves it.
  private[binary] final class Op(val role: String, val op: String, val entity: String = null,
      val action: String = null, val args: Seq[String] = Nil, val fields: JMap[String, Object] = JMap.of(),
      val text: Seq[String] = Nil) {

    val select: JMap[String, Object] = if (action == null) JMap.of() else JMap.of("$action", action)
  }

  // What the braces stand for: of one part, or of the whole file.
  private[binary] final class Values(val plain: Map[String, Object], sums: Map[String, BinaryChecksum]) {
    def filled(text: String): Object = text match {
      case Lone(name) => plain(name)
      case _ => Braces.replaceAllIn(text, found => Matcher.quoteReplacement(
        if (Hashes.contains(found.group(1))) sums(found.group(1)).digest(found.group(2) != null)
        else String.valueOf(plain.getOrElse(found.group(1), null))))
    }
  }

  private[binary] def scalar(value: Object): Boolean = value != null && BinarySessions.scalar(value)

  private[binary] def countOf(value: Object): java.lang.Long = value match {
    case text: String if text.matches("[0-9]+") =>
      try wholeOf(java.lang.Long.valueOf(text)) catch { case _: NumberFormatException => null }
    case _ => wholeOf(value)
  }

  private[binary] def braced(text: Object): Boolean = Braces.findFirstIn(String.valueOf(text)).nonEmpty

  private[binary] def hashesIn(texts: Seq[String]): Seq[String] = {
    val names = texts.flatMap(text => Braces.findAllMatchIn(text).map(_.group(1)))
    Hashes.filter(names.contains)
  }

  private[binary] def textsOf(item: Object): Seq[String] = (item match {
    case text: String => Seq[Object](text)
    case list: JList[_] => list.toArray.toSeq
    case _ => asMap(item).values.toArray.toSeq
  }).collect { case text: String => text }

  // The paths of the values that operations take from the session's record.
  private[binary] def recordPaths(ops: Seq[Op]): Seq[String] =
    ops.flatMap(op => textsOf(op.fields)).filterNot(braced)

  // The size of the parts that an upload has begun with, which the rest of it keeps.
  private[binary] def begun(state: SessionState): java.lang.Long =
    if (state.resumed || (state.offset != null && 0L < state.offset.longValue)) state.part else null

  private[binary] def statusOf(err: RuntimeException): Int = err match {
    case known: SdkError => known.status
    case _ => -1
  }

  // Whether another request can be answered otherwise: none answered this one, or
  // its answer says so.
  private[binary] def passing(err: RuntimeException): Boolean = {
    val status = statusOf(err)
    Passing.contains(status) || 500 <= status || (status < 300 && !BinarySessions.refusal(err))
  }

  private[binary] def ceilDiv(value: Long, by: Long): Long = value / by + (if (0L == value % by) 0L else 1L)

  // A value as it is compared: an entity tag without its quotes or its mark as weak.
  private def compared(value: Object): String = value match {
    case _: JMap[_, _] | _: JList[_] => Struct.jsonify(value, JMap.of("indent", 0))
    case _ => Plain.wireText(value).replaceFirst("^W/", "").replaceFirst("^\"(.*)\"\\z", "$1")
  }

  private def valuesIn(record: Object): Seq[String] = (record match {
    case list: JList[_] => list.toArray.toSeq
    case _ => asMap(record).values.toArray.toSeq
  }).flatMap(value => compared(value) +: (if (value.isInstanceOf[JMap[_, _]]) valuesIn(value) else Nil))

  // Whether a record of the API's own list is of the part that an entry names.
  private[binary] def lists(record: Object, entry: Object): Boolean = {
    val values = valuesIn(record)
    entry match {
      case named: JMap[_, _] => asMap(named).asScala.forall { (name, value) =>
        val stated = Struct.getprop(record, name, null)
        value == null || (if (stated == null) values.contains(compared(value)) else compared(stated) == compared(value))
      }
      case _ => values.contains(compared(entry))
    }
  }

  def way(to: BinarySending): BinarySessions.Way = new PartsWay(to)

  // An upload begins with a create, or goes on with the record that a load finds, and
  // its other operations take what either was given, but for the key of that call.
  def found(ctx: Context, state: SessionState): SessionState = {
    val op = ctx.op.name
    if (!Seq("create", "load").contains(op) ||
        Struct.getprop(Struct.getprop(ctx.point, "select", null), "$action", null) != null) return state
    val entity = ctx.entity.asInstanceOf[SdkEntity]
    val upload = new Upload(entity, ctx)
    val key = Plain.plain(Struct.getprop(ctx.result.resdata, upload.field, null))
    val of = if (scalar(key)) Plain.wireText(key) else null
    val args = Seq("query", "header", "cookie").flatMap(Param.callArgs(ctx, _))
    val keys = args.collect { case (name, wire, _, _) if wire.equalsIgnoreCase(BinarySessions.keyHeader(ctx)) => name }
    val given0 = new LinkedHashMap[String, Object]()
    if (ctx.spec != null) given0.putAll(asMap(ctx.spec.params))
    args.foreach { case (name, _, value, _) => given0.put(name, value) }
    given0.entrySet.removeIf(one => keys.contains(one.getKey) || !scalar(one.getValue))
    val next = new SessionState()
    next.of = of
    next.args = given0
    if ("create" == op) {
      // A match from before this create would name another record.
      if (of != null && Struct.getprop(entity.heldMatch(), upload.name, null) != null) {
        val matched = new LinkedHashMap[String, Object](asMap(entity.heldMatch()))
        matched.put(upload.name, key)
        entity.hold(entity.heldData(), matched)
      }
      val sent = new LinkedHashMap[String, Object]()
      for (name <- upload.operations().flatMap(_.args) if !keys.contains(name)) {
        val value = Plain.plain(Struct.getprop(ctx.reqdata, name, null))
        if (value != null) sent.put(name, value)
      }
      next.sent = sent
      return next
    }
    if (of != null && state.of != null && of != state.of) return next
    if (state.of == null) state.of = of
    val all = new LinkedHashMap[String, Object](asMap(state.args))
    all.putAll(given0)
    state.args = all
    state
  }

  // The count of an upload is that of one record: an entity that stands for another
  // begins afresh.
  def counted(entity: SdkEntity, ctx: Context, state: SessionState): SessionState = {
    val key = new Upload(entity, ctx).key()
    val of = if (key == null) null else Plain.wireText(key)
    if (of != null && state.of != null && of != state.of) {
      val next = new SessionState()
      next.of = of
      return next
    }
    if (state.of == null) state.of = of
    state
  }

  // What another client needs to go on: all that the operations take from this entity.
  def token(entity: SdkEntity, ctx: Context, state: SessionState): BinaryPartsToken = {
    val upload = new Upload(entity, ctx)
    val ops = upload.operations()
    val key = upload.key()
    val matched = new LinkedHashMap[String, Object]()
    for (op <- ops; name <- op.args) matched.put(name, upload.arg(state, op, name))
    recordPaths(ops).foreach(path => matched.put(path, upload.value(path, null)))
    matched.put(upload.name, key)
    matched.putAll(asMap(entity.matchArgs()))
    matched.replaceAll((_, value) => Plain.plain(value))
    matched.values.removeIf(value => !scalar(value))

    val token = new LinkedHashMap[String, Object]()
    token.put("match", matched)
    state.synchronized {
      token.put("offset", if (state.offset == null) java.lang.Long.valueOf(0L) else state.offset)
      token.put("size", if (state.size != null) state.size else asMap(upload.session.get("size")).get("total") match {
        case total: String => countOf(upload.value(total, null))
        case _ => null
      })
      token.put("sha256", state.sha256)
      token.put("part", if (state.part != null) state.part else upload.fixed(null))
      token.put("parts", if (state.parts == null) null else Struct.clone(state.parts))
    }
    token.values.removeIf(_ == null)
    new BinaryPartsToken(token, key)
  }

  // The entity that a token stands for. Its match takes what found the upload alone, so
  // that a value of the record fills no argument that happens to have its name.
  def resume(entity: SdkEntity, ctx: Context, token: JMap[String, Object],
      invalid: String => SdkError): BinaryPartsResumed = {
    val upload = new Upload(entity, ctx)
    val offset = wholeOf(token.get("offset")).longValue
    val size = wholeOf(token.get("size"))
    val part = wholeOf(token.get("part"))
    if (token.get("part") != null && (part == null || part < 1)) {
      throw invalid("holds a size of its parts that is no whole number above 0")
    }
    if (if (part == null) 0L < offset else 0L != offset % part && (size == null || offset != size.longValue)) {
      throw invalid("holds an offset that no part ends at")
    }
    val parts = token.get("parts") match { case list: JList[_] => list.asInstanceOf[JList[Object]]; case _ => null }
    if (token.get("parts") != null && (parts == null || parts.toArray.contains(null))) {
      throw invalid("holds parts that are no list of what each was answered")
    }
    val sent = if (part == null) 0L else ceilDiv(offset, part)
    val empty = size != null && 0L == size.longValue && part != null && parts != null && 1 == parts.size
    if (if (parts == null) 0L < sent && asMap(upload.session.get("complete")).get("list") != null
      else sent != parts.size.toLong && !empty) {
      throw invalid("holds another number of parts than its offset says")
    }
    val state = new SessionState()
    state.offset = java.lang.Long.valueOf(offset)
    state.size = size
    state.sha256 = token.get("sha256").asInstanceOf[String]
    state.resumed = true
    state.part = part
    state.parts = if (parts == null) null else Struct.clone(parts).asInstanceOf[JList[Object]]

    val ops = upload.operations()
    val recorded = recordPaths(ops) ++ ops.flatMap(op => op.args.filter(name => upload.named(op, name).isEmpty))
    val matched = new LinkedHashMap[String, Object](asMap(token.get("match")))
    val next = entity.make().asInstanceOf[SdkEntity]
    next.data(new LinkedHashMap[String, Object](matched))
    matched.keySet.removeIf(name => upload.name != name && recorded.contains(name))
    next.matchArgs(matched)
    new BinaryPartsResumed(next, counted(next, ctx, state), new Upload(next, ctx).key())
  }
}

// An entity as the upload's operations see it.
private final class Upload(val entity: SdkEntity, val ctx: Context) {

  import BinarySessions.{asList, asMap}
  import PartsPlugin._

  private val fact = Struct.getpath(ctx.config, java.util.List.of("entity", entity.getName()))

  val session: JMap[String, Object] = asMap(Struct.getprop(fact, "session", null))

  // The entity's key: its name in a match, and its field in a record.
  val name: String = known("name", "id")
  val field: String = known("field", name)

  private def known(which: String, fallback: String): String =
    Struct.getprop(Struct.getprop(fact, "id", null), which, null) match {
      case text: String if text.nonEmpty => text
      case _ => fallback
    }

  // The operation that has this role in the upload, else null.
  def op(role: String): Op = {
    val stated = asMap(session.get(role))
    def text(name: String): String = stated.get(name) match { case one: String => one; case _ => null }
    if (stated.isEmpty) null
    else new Op(role, text("op"), text("entity"), text("action"), textsOf(stated.get("args")),
      asMap(stated.get("fields")), textsOf(stated.get("text")))
  }

  private def pointsOf(op: Op): Seq[Object] = asList(Struct.getpath(ctx.config,
    java.util.List.of("entity", if (op.entity == null) entity.getName() else op.entity, "op", op.op, "points")))
    .toArray.toSeq

  // The arguments of an operation's endpoints.
  private def argsOf(op: Op): Seq[Object] =
    pointsOf(op).filter(point => op.action == asMap(Struct.getprop(point, "select", null)).get("$action"))
      .flatMap(point => Arguments.flatMap(kind => Param.declaredArgs(point, kind)))

  // The plain load of the entity, with those of its arguments that are kept.
  def load(keeps: Object => Boolean): Op = new Op("load", "load", args =
    argsOf(new Op("load", "load")).filter(keeps).map(arg => String.valueOf(Struct.getprop(arg, "name", null))))

  // The operations of an upload, and the plain load of its entity with what that requires.
  def operations(): Seq[Op] = Seq("part", "complete", "abort", "held").map(op).filter(_ != null) :+
    load(arg => java.lang.Boolean.TRUE == Struct.getprop(arg, "reqd", null))

  // The key of the record that an entity stands for, which its match names first.
  def key(): Object = Seq(Struct.getprop(entity.heldMatch(), name, null), Struct.getprop(entity.heldData(), field, null))
    .map(Plain.plain).find(scalar).orNull

  // The record that an entity holds, unless its match names another.
  private def record(): Object = {
    val held = entity.heldData()
    val own = Struct.getprop(held, field, null)
    if (!scalar(own) || Plain.wireText(own) == Plain.wireText(key())) held else null
  }

  // The value at a path of the session's record, from the entity or else from what a
  // load told. A token holds each under the whole of its path.
  def value(path: String, told: Object): Object = {
    val own = if (path == field) key() else null
    if (own != null) own
    else Seq(record(), told).iterator.map { from =>
      val whole = Struct.getprop(from, path, null)
      if (whole == null) BinarySessions.valueAt(path, from, null) else whole
    }.find(_ != null).orNull
  }

  // The size of each part that the API fixes, by a number or in the session's record.
  def fixed(told: Object): java.lang.Long = {
    val part = countOf(asMap(session.get("size")).get("part") match {
      case path: String => value(path, told)
      case stated => stated
    })
    if (part == null || part < 1) null else part
  }

  // Whether a call must give an argument, for each endpoint that takes one of that name.
  def named(op: Op, name: String): Seq[Boolean] = argsOf(op).filter(arg => name == Struct.getprop(arg, "name", null))
    .map(arg => java.lang.Boolean.TRUE == Struct.getprop(arg, "reqd", null))

  // What the caller gave for an argument that the session leaves open. One that the
  // operation requires can also stand in the record, or in what opened the upload.
  def arg(state: SessionState, op: Op, name: String): Object = {
    def first(held: Object*): Object = held.iterator.map(Struct.getprop(_, name, null)).find(_ != null).orNull
    if (name == this.name) return key()
    val stated = first(entity.heldMatch(), state.args)
    val required = named(op, name)
    if (stated != null || !(required.isEmpty || required.contains(true))) stated else first(record(), state.sent)
  }

  // A record without its link, which is a secret that no receipt holds.
  def unlinked(op: Op, record: Object): Object = {
    val out = Struct.clone(record)
    val facts = pointsOf(op).flatMap(point => asList(Struct.getprop(point, "links", null)).toArray.toSeq)
    facts.flatMap(fact => Seq("url", "expires", "method", "fields", "digest").map(Struct.getprop(fact, _, null)) ++
      textsOf(Struct.getprop(fact, "headers", null))).foreach {
      case path: String =>
        val cut = path.lastIndexOf('.')
        (if (cut < 0) out else Struct.getpath(out, path.substring(0, cut))) match {
          case at: JMap[_, _] => at.remove(path.substring(cut + 1))
          case _ =>
        }
      case _ =>
    }
    out
  }

  // An instance that runs an operation in the entity's place.
  def instance(op: Op): SdkEntity = if (op.entity == null) BinarySessions.copyOf(entity)
    else entity.asInstanceOf[BinarySessionEntity].sessionEntity(op.entity)
}

private final class PartsWay(to: BinarySending) extends BinarySessions.Way {

  import BinarySessions.{Read, Said, asMap, valueAt}
  import PartsPlugin._

  val ctx: Context = to.ctx

  val call: String = "send()"

  val signals: Boolean = true

  private val feature = to.feature
  private val state = to.state
  private val upload = new Upload(to.entity, to.ctx)
  private val part = upload.op("part")
  private val complete = upload.op("complete")
  private val bytes = asMap(asMap(upload.session.get("part")).get("bytes"))
  private val first = countOf(asMap(upload.session.get("part")).get("first")) match {
    case null => 1L
    case stated => stated.longValue
  }
  private val buffer = Math.min(ArrayMax,
    Transfer.numericOption(OptionUtility.option(ctx, OptionUtility.OPTION.get("limit.buffer")), MaxBuffer))
  private var size = 0L

  // The session's record as a load told it, for what the entity does not hold.
  private var record: Object = null
  private var ready = false

  // The hashes of the whole file, once the first append has begun them.
  private var sums: Map[String, BinaryChecksum] = null
  private var heard = new Heard()
  private var failures = 0
  private var emptied = false
  private var last: SdkEntity = null

  // The parts that the API does not hold, and those of them that are still to go again.
  private var lacked: Seq[Long] = Nil
  private val owed = mutable.Queue[Int]()

  private def stated(name: String): Object = asMap(upload.session.get("complete")).get(name)

  private def sizes(name: String): Object = asMap(upload.session.get("size")).get(name)

  private def held: Long = if (state.offset == null) 0L else state.offset.longValue

  // How far the SDK itself has counted: no request asks the API for it.
  def offset(): Read = {
    if (!ready) {
      plugins()
      reach(recordPaths(Seq(part, complete).filter(_ != null)) ++
        (if (begun(state) == null) textsOf(sizes("part")) else Nil) ++
        (if (to.source.size < 0 && state.size == null) textsOf(sizes("total")) else Nil))
      ready = true
    }
    val total = sizes("total") match { case path: String => countOf(upload.value(path, record)); case _ => null }
    new Read(held, total, null, null, true)
  }

  // The size of each part but the last: the token's, the one that the API fixes, or
  // one that its limits allow.
  override def cut(size: Long, chunk: Long): java.lang.Long = {
    val kept = begun(state) match { case null => upload.fixed(record); case own => own }
    val part = if (kept == null) chosen(size, chunk) else kept.longValue
    if (buffer < Math.min(part, size - held) && !to.source.replayable) {
      throw ctx.makeError("binary_source_refused", "A stream is sent in parts that " +
        OptionUtility.path("limit.buffer") + " (" + buffer + " bytes) can hold, and each of this " +
        "upload has " + part + ": raise it, or give a source that can be read again (bytes " +
        "or a file).")
    }
    if (0L == size && statedOfPart().exists(_.contains("{range}"))) {
      throw ctx.makeError("binary_source_refused", "This upload states the range of each " +
        "part, and an empty file has none.")
    }
    this.size = size
    state.part = java.lang.Long.valueOf(part)
    state.part
  }

  def append(cursor: SessionCursor, offset: Long, length: Long, last: Boolean): Said = {
    heard = new Heard()
    try {
      sum(cursor, offset)
      if (0 < length || (0L == size && !emptied && (state.parts == null || state.parts.isEmpty))) {
        send(cursor, Math.toIntExact(offset / state.part.longValue))
      }
      else if (!cursor.again(offset)) cursor.hold(ctx, offset, 0)
      if (last) finish(cursor)
      new Said(offset + length, java.lang.Boolean.valueOf(last))
    }
    catch { case err: RuntimeException => failed(err) }
  }

  // A failure that another request can mend goes to the loop, as does a session that
  // is gone. Any other ends the call, and the token stays as good as it was.
  private def failed(err: RuntimeException): Said = {
    val link = err match { case known: SdkError => known.code != null && known.code.startsWith("binary_link_"); case _ => false }
    if (!heard.sent || !(passing(err) || (!link && Seq(404, 410).contains(statusOf(err))))) throw err
    failures += 1
    new Said(-1L, null, err, answered("retry-after"))
  }

  private def answered(name: String): String = if (heard.headers == null) null else heard.headers.get(name)

  // What the model says of one part, to its own operation and to the completion.
  private def statedOfPart(): Seq[String] = textsOf(part.fields) ++ textsOf(stated("item"))

  private def plugins(): Unit = {
    val call = new BinaryCall(upload.entity, null, ctx, "", part.op, JMap.of(), "write")
    if (hashesIn(statedOfPart() ++ textsOf(stated("fields"))).nonEmpty) {
      feature.pluginOf[BinaryDigestPlugin](call, "digest", "An upload in parts that states a hash")
    }
    if ("link" == bytes.get("kind")) {
      feature.pluginOf[BinaryIndirectPlugin](call, "indirect", "An upload whose parts go to a link")
    }
  }

  // Loads the session once where the entity lacks one of these values.
  private def reach(paths: Seq[String]): Unit =
    if (java.lang.Boolean.TRUE == upload.session.get("loads") && paths.exists(upload.value(_, null) == null)) {
      val load = upload.load(_ => true)
      record = ask(load, args(load, null), control()).asInstanceOf[SdkEntity].heldData()
    }

  private def chosen(size: Long, chunk: Long): Long = {
    def limit(name: String, fallback: Long): Long = countOf(sizes(name)) match {
      case null => fallback
      case stated => stated.longValue
    }
    val max = limit("max", Long.MaxValue)
    val multiple = limit("multiple", 1L)
    val least = multiple * ceilDiv(
      Seq(limit("min", 1L), ceilDiv(size, limit("count", Long.MaxValue)), 1L).max, multiple)
    val most = multiple * (max / multiple)
    if (least <= most) return Math.min(most, Math.max(least, chunk - chunk % multiple))
    if (size <= max) return Math.max(size, 1L)
    val limits = Seq(("min", "at least ", " bytes"), ("max", "at most ", " bytes"),
      ("multiple", "a multiple of ", " bytes"), ("count", "at most ", " of them"))
      .collect { case (name, before, after) if countOf(sizes(name)) != null => before + countOf(sizes(name)) + after }
    throw ctx.makeError("binary_source_refused", "No size of a part suits a file of " + size +
      " bytes here: this upload takes parts of " + limits.mkString(", ") + ".")
  }

  private def checksums(names: Seq[String]): Map[String, BinaryChecksum] =
    names.map(name => name -> feature.plugin("digest").asInstanceOf[BinaryDigestPlugin].checksum(name)).toMap

  // Begins the hashes of the whole file, of which another call can have sent the first parts.
  private def sum(cursor: SessionCursor, offset: Long): Unit =
    if (sums == null) {
      sums = checksums(hashesIn(textsOf(stated("fields"))))
      sums.values.foreach(cursor.taps.add(_))
      if (sums.nonEmpty && 0 < offset) through(cursor.slice(0, offset), Nil)
    }

  private def through(source: BinarySourceBase, sums: Iterable[BinaryHasher]): Unit = {
    val buf = new Array[Byte](65536)
    try {
      val in = source.open(ctx)
      try {
        var n = in.read(buf)
        while (0 <= n) {
          sums.foreach(_.update(buf, 0, n))
          n = in.read(buf)
        }
      }
      finally in.close()
    }
    catch { case err: IOException => throw new UncheckedIOException(err.getMessage, err) }
  }

  // Sends one part, from memory where it fits there. What it counts as it lands is
  // set at once, so that a token taken at any time is whole.
  private def send(cursor: SessionCursor, index: Int): Unit = {
    val source = to.source
    val step = state.part.longValue
    val offset = index * step
    val size = Math.min(step, this.size - offset)
    val end = offset + size
    val number = java.lang.Long.valueOf(first + index)
    heard = new Heard()
    val piece = if (size <= buffer) BinarySource.bytes(cursor.hold(ctx, offset, size), source.name, source.mediaType)
      else cursor.slice(offset, size)
    val hashes = checksums(hashesIn(statedOfPart()))
    if (hashes.nonEmpty) through(piece, hashes.values)
    val values = new Values(Map("number" -> number, "offset" -> java.lang.Long.valueOf(offset),
      "size" -> java.lang.Long.valueOf(size),
      "range" -> ("bytes " + offset + "-" + (end - 1) + "/" + this.size)), hashes)
    val transfer = to.transfer
    transfer.put("part", number)
    transfer.put("count", java.lang.Long.valueOf(held))
    transfer.put("total", java.lang.Long.valueOf(this.size))
    transfer.put("attempt", java.lang.Integer.valueOf(1 + failures))
    transfer.get("tick").asInstanceOf[BodyPlan.Tick](true)

    val told = ask(args(part, values), control(), piece, index)
    val entry = if (stated("list") == null) null else this.entry(values)
    val sha256 = if (held < end) cursor.settled(ctx, end) else null
    state.synchronized {
      if (held < end) {
        state.offset = java.lang.Long.valueOf(end)
        state.sha256 = sha256
      }
      if (entry != null) {
        val parts = if (state.parts == null) new ArrayList[Object]() else new ArrayList[Object](state.parts)
        while (parts.size <= index) parts.add(null)
        parts.set(index, entry)
        state.parts = parts
      }
    }
    transfer.remove("part")
    last = told
    emptied = 0L == this.size
  }

  // What the completion will list of the part that has just been answered.
  private def entry(values: Values): Object = {
    val record = heard.record
    def lacks(what: String): SdkError = BinarySessions.conflict(ctx, "answered part " + values.plain("number") +
      " without " + what + ", which the completion lists")
    def at(path: Object): Object =
      (if (braced(path)) values.filled(String.valueOf(path)) else valueAt(path, record, heard.headers)) match {
        case null => throw lacks("its " + path)
        case value => value
      }
    stated("item") match {
      case path: String => at(path)
      case named: JMap[_, _] =>
        val out = new LinkedHashMap[String, Object]()
        asMap(named).forEach((name, path) => out.put(name, at(path)))
        out
      case _ => if (record == null) throw lacks("a record") else upload.unlinked(part, record)
    }
  }

  // What an operation is given: what found the upload, then what the model names.
  private def args(op: Op, values: Values): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    op.args.foreach(name => out.put(name, upload.arg(state, op, name)))
    op.fields.forEach { (name, stated) =>
      val text = String.valueOf(stated)
      val value = if (values != null && braced(text)) values.filled(text) else upload.value(text, record)
      out.put(name, if (value != null && op.text.contains(name)) Plain.wireText(value) else value)
    }
    out.values.removeIf(_ == null)
    out
  }

  // The entity that the operation made, or the list that it answered.
  private def ask(op: Op, args: JMap[String, Object], control: JMap[String, Object]): Object = {
    val told = this.told(op, 0, control)
    BinaryCall.run(told, op.op, joined(args, op.select), control) match {
      case list: JList[_] => list
      case _ => told
    }
  }

  private def ask(args: JMap[String, Object], control: JMap[String, Object], piece: BinarySourceBase,
      index: Int): SdkEntity = {
    val told = this.told(part, index, control)
    val transfer = feature.newTransfer("", "write", null, null)
    transfer.put("total", java.lang.Long.valueOf(piece.size))
    if ("link" == bytes.get("kind")) {
      val filed = Filed(if (Writes.contains(part.op)) part.op else "update", part.action)
      feature.plugin("indirect").asInstanceOf[BinaryIndirectPlugin].write(feature,
        new BinaryCall(told, null, ctx, String.valueOf(bytes.get("slot")), part.op, part.select, "write", filed, true),
        piece, JMap.of("args", args), control, transfer)
    }
    else {
      val passed = joined(args, part.select)
      passed.put(if ("raw" == bytes.get("kind")) Media.RawBody else String.valueOf(bytes.get("field")), piece)
      BinaryCall.run(told, part.op, passed, joined(control, JMap.of("transfer", transfer)))
    }
    told
  }

  private def joined(one: JMap[String, Object], other: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object](one)
    out.putAll(other)
    out
  }

  // The instance that runs an operation of the upload, which the caller's entity
  // learns nothing from, and whose answer is heard.
  private def told(op: Op, index: Int, control: JMap[String, Object]): SdkEntity = {
    heard = control.get("heard").asInstanceOf[Heard]
    heard.of = new Heard.Of(upload.entity.getName(), upload.key(), op.role, index, count)
    upload.instance(op)
  }

  // How many parts the file has. An empty one is a part.
  private def count: Long = if (state.part == null) 1L else Math.max(1L, ceilDiv(size, state.part.longValue))

  private def control(): JMap[String, Object] = {
    val out = BinarySessions.innerCtrl(ctx, to.ctrl)
    out.remove("paging")
    out.put("throw", java.lang.Boolean.TRUE)
    out.put("heard", new Heard())
    if (to.ctrl != null && to.ctrl.get("explain") != null) out.put("explain", to.ctrl.get("explain"))
    out
  }

  // The end of the upload: its completion where it has one, else its last part.
  private def finish(cursor: SessionCursor): Unit = {
    var told = if (complete == null) last else null
    while (complete != null && told == null) {
      while (owed.nonEmpty) {
        send(cursor, owed.head)
        owed.dequeue()
      }
      try told = completed()
      catch { case err: RuntimeException => lack(cursor, err) }
    }
    if ((if (complete == null) part else complete).entity != null) state.answer = if (complete == null) null else told
    else if (told != null) {
      val matched = new LinkedHashMap[String, Object](asMap(upload.entity.heldMatch()))
      val key = upload.key()
      if (key != null) matched.put(upload.name, key)
      upload.entity.hold(told.heldData(), matched)
    }
    state.answered = true
  }

  // An API that still puts the parts together says when to ask again.
  private def completed(): SdkEntity = {
    val attempts = BinarySessions.option(asMap(feature.optionsOf.get("session")).get("attempts"), BinarySessions.Attempts)
    val args = this.args(complete, new Values(Map("size" -> java.lang.Long.valueOf(size)), sums))
    val list = stated("list")
    if (list != null) args.put(String.valueOf(list), if (state.parts == null) new ArrayList[Object]() else state.parts)

    @tailrec
    def asking(asked: Long): SdkEntity = {
      val told = ask(complete, args, control()).asInstanceOf[SdkEntity]
      val after = answered("retry-after")
      val wait = if (202 != heard.status || after == null) -1L else Media.retryAfterMs(after, System.currentTimeMillis())
      if (wait < 0) told
      else {
        if (attempts <= asked) {
          val err = BinarySessions.conflict(ctx, "holds every part, and the API still works on " +
            "them: send again later, with the token, to ask it once more")
          err.status = heard.status
          throw err
        }
        pause(wait)
        asking(asked + 1)
      }
    }
    asking(1L)
  }

  // A call that was given up on meanwhile says so in its next request.
  private def pause(wait: Long): Unit =
    try feature.pause(ctx, wait, BinarySessions.signalOf(to.ctrl)) catch { case _: SdkError => }

  // A completion that was refused goes again after the parts that the API's own list
  // lacks. Without one, or where it lacks none, the refusal stands.
  private def lack(cursor: SessionCursor, refusal: RuntimeException): Unit = {
    val held = upload.op("held")
    val answer = heard
    val status = statusOf(refusal)
    if (status < 400 || 500 <= status || passing(refusal) || Unexplained.contains(status)) throw refusal
    if (lacked.nonEmpty) throw incomplete(refusal, "also after they were sent again")
    if (held == null) throw refusal
    val records =
      try listed(held)
      catch {
        case err: RuntimeException =>
          if (heard.sent && passing(err)) throw err
          heard = answer
          throw refusal
      }
    heard = answer
    val missing = (0 until Math.toIntExact(count)).filter { index =>
      val entry = if (stated("list") == null) java.lang.Long.valueOf(first + index) else state.parts.get(index)
      !records.exists(lists(_, entry))
    }
    if (missing.isEmpty) throw refusal
    lacked = missing.map(first + _)
    if (missing.exists(index => !cursor.again(index * state.part.longValue))) {
      throw incomplete(refusal, "and the source, a stream, cannot give them again")
    }
    owed.enqueueAll(missing)
  }

  // The API's own list of the parts. Each page holds one at least, which bounds how
  // many are asked for.
  private def listed(held: Op): Seq[Object] = {
    val control = this.control()
    val paging = new LinkedHashMap[String, Object]()
    control.put("paging", paging)
    val args = this.args(held, null)
    val records = mutable.ArrayBuffer[Object]()
    var asked = 0L
    var more = true
    while (more) {
      val page = ask(held, args, control) match { case list: JList[_] => list.toArray.toSeq; case one => Seq(one) }
      page.foreach(entity => records += entity.asInstanceOf[SdkEntity].data())
      asked += 1
      more = java.lang.Boolean.TRUE == paging.get("hasMore") && asked < count
    }
    records.toSeq
  }

  private def incomplete(refusal: RuntimeException, why: String): SdkError = {
    val status = statusOf(refusal)
    val err = ctx.makeError("binary_parts_incomplete", "The API does not hold these parts of " +
      "the upload: " + lacked.mkString(", ") + ". It refused to complete it (HTTP " +
      status + "), " + why + ".")
    err.status = status
    err.initCause(refusal)
    err
  }
}
