package SCALAPACKAGE.utility

import java.util.{LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core._

// The operation that hands out a link to a slot's bytes. `session` names the
// kinds of upload session that the link to a write can open, null for none.
final case class BinaryLinkDef(op: String, action: String, session: JList[String])

// A slot the entity component derived from the model: the action whose
// points move its bytes ("" for the entity's own), the operations that read
// and write them (null for none), the most bytes that write takes (-1 where it
// states none), and, by direction, the links to them.
final case class BinarySlotDef(action: String, read: String, write: String, max: Long = -1L,
    link: JMap[String, BinaryLinkDef] = JMap.of()) {

  def op(way: String): String = if ("read" == way) read else write
}

// An entity's named bytes. Each call is one run of the entity's own
// operation on the slot's point. In core only whole, in-memory bodies move;
// with the binary feature active, every call is the feature's.
class BinaryHandle[E <: SdkEntity](entity: E, entctx: Context, slots: JMap[String, BinarySlotDef],
    slot0: String) {

  private val slot: String = if (slot0 == null) "" else slot0

  private val slotdef: BinarySlotDef = slots.get(slot)

  def name: String = slot

  // The whole body, or one range of it, within maxBuffer.
  def bytes(opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): Array[Byte] = {
    val c = call("read")
    val f = feature(null)
    if (f != null) return f.bytes(c, opts, ctrl)
    if (opts != null && opts.get("range") != null) throw inactive("read a range")
    val transfer = new LinkedHashMap[String, Object]()
    transfer.put("slot", slot)
    transfer.put("direction", "read")
    c.run(c.select, withTransfer(ctrl, transfer))
    transfer.get("bytes") match {
      case b: Array[Byte] => b
      case _ => Array.emptyByteArray
    }
  }

  // Sends a source as the slot's body, or the rest of it to the upload session
  // of the token given as `resume`; resolves to the entity.
  def put(source: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): E = {
    val c = if (opts == null || opts.get("resume") == null) call("write", source, opts) else resumed()
    val f = feature(null)
    if (f != null) return f.put(c, source, opts, ctrl).asInstanceOf[E]
    val transfer = new LinkedHashMap[String, Object]()
    transfer.put("slot", slot)
    transfer.put("direction", "write")
    val reqdata = new LinkedHashMap[String, Object](c.select)
    reqdata.put(Media.RawBody, source)
    c.run(reqdata, withTransfer(ctrl, transfer))
    entity
  }

  // Where the slot's bytes move, for a caller that moves them itself: a
  // capability, so a secret. The entity's record is left as it is.
  def link(way: String, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): JMap[String, Object] = {
    val c = linked(way)
    feature("link").link(c, opts, ctrl)
  }

  // The body as it arrives, at constant memory: an InputStream whose last
  // read verifies the length and the digest.
  def stream(opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): java.io.InputStream = {
    val c = call("read")
    feature("stream").stream(c, opts, ctrl)
  }

  def open(opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): java.io.InputStream = {
    val c = call("read")
    feature("open").stream(c, opts, ctrl)
  }

  // The body copied into an OutputStream or a callback; resolves to the entity.
  def pipe(sink: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): E = {
    val c = call("read")
    feature("pipe").pipe(c, sink, opts, ctrl).asInstanceOf[E]
  }

  // The body written to the caller's path; resolves to the entity.
  def save(path: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): E = {
    val c = call("read")
    feature("save").save(c, path, opts, ctrl).asInstanceOf[E]
  }

  // Under the server's name, once made safe; resolves to the entity.
  def saveInto(dir: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): E = {
    val c = call("read")
    feature("saveInto").saveInto(c, dir, opts, ctrl).asInstanceOf[E]
  }

  // What the server said of the last completed transfer of this slot.
  def info(): JMap[String, Object] = {
    known()
    val f = feature(null)
    if (f == null) null else f.info(entity, slot)
  }

  // What resumes this slot's last partial download or session upload: a secret.
  def token(): JMap[String, Object] = {
    known()
    val f = feature(null)
    if (f == null) null else f.token(entity, slot)
  }

  private def feature(what: String): BinaryTransfers = {
    val f = if (entctx.client == null) null else entctx.client.binaryFeature
    if (f == null && what != null) throw inactive(what)
    f
  }

  private def call(way: String, source: Object = null, opts: JMap[String, Object] = null): BinaryCall = {
    val sd = known()
    if (sd.link.get(way) != null && (sd.op(way) == null || over(sd, source, opts))) return linked(way)
    if (sd.op(way) == null) throw refused(way, ".")
    of(way, sd.op(way), sd.action, null)
  }

  private def resumed(): BinaryCall = {
    val sd = known()
    val link = sd.link.get("write")
    if ((link == null || link.session == null) && (sd.write != null || link != null)) {
      throw entctx.makeError("binary_resume_invalid", "The binary slot \"" + slot + "\" of entity \"" +
        entity.getName() + "\" is not written in an upload session, so no token resumes a write of it.")
    }
    linked("write")
  }

  // More than the direct write takes, which goes by the link where this SDK can.
  private def over(sd: BinarySlotDef, source: Object, opts: JMap[String, Object]): Boolean = {
    if (sd.max < 0) return false
    val src = Binary.asSource(source)
    val size: Object = if (src != null && 0 <= src.size) java.lang.Long.valueOf(src.size)
      else if (opts == null || sd.link.get("write").session == null) null else opts.get("size")
    size match {
      case n: java.lang.Number => sd.max < n.doubleValue && links
      case _ => false
    }
  }

  private def links: Boolean = {
    val f = feature(null)
    f != null && f.links() != null
  }

  // The call that gets the slot's link, filed as the one it stands for.
  private def linked(way: String): BinaryCall = {
    val sd = known()
    val link = if (way == null) null else sd.link.get(way)
    if (link == null) throw refused(way, " by a link.")
    if (!links) throw unlinked(way)
    val writes = if (Seq("create", "update", "patch").contains(link.op)) link.op else "update"
    of(way, link.op, link.action, Filed(if (sd.op(way) != null) sd.op(way) else if ("read" == way) "load" else writes,
      if ("" == slot) null else slot))
  }

  private def of(way: String, op: String, action: String, filed: Filed): BinaryCall = {
    val select = new LinkedHashMap[String, Object]()
    if (action != null && "" != action) select.put("$action", action)
    new BinaryCall(entity, null, entctx, slot, op, select, way, filed)
  }

  private def withTransfer(ctrl: JMap[String, Object], transfer: JMap[String, Object]): JMap[String, Object] = {
    val merged = if (ctrl == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](ctrl)
    merged.put("transfer", transfer)
    merged
  }

  private def known(): BinarySlotDef = {
    if (slotdef == null) {
      throw entctx.makeError("binary_slot_unknown", "Entity \"" + entity.getName() +
        "\" has no binary slot \"" + slot + "\".")
    }
    slotdef
  }

  private def refused(way: String, why: String): SdkError =
    entctx.makeError("binary_slot_direction", "The binary slot \"" + slot + "\" of entity \"" +
      entity.getName() + "\" cannot be " + (if ("read" == way) "read" else "written") + why)

  private def unlinked(way: String): SdkError =
    entctx.makeError("binary_feature_inactive", "The binary slot \"" + slot + "\" of entity \"" +
      entity.getName() + "\" is " + (if ("read" == way) "read" else "written") + " by a link: that " +
      "needs the binary feature's indirect plugin, which this SDK does not have active.")

  private def inactive(what: String): SdkError =
    entctx.makeError("binary_feature_inactive", "The binary slot \"" + slot + "\" of entity \"" +
      entity.getName() + "\" cannot " + what + " without the binary feature; in core it answers " +
      "bytes() and put().")
}
