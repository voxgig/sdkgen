package SCALAPACKAGE.utility

import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.core._

// A slot the entity component derived from the model: the action whose
// points move its bytes ("" for the entity's own), and the operations that
// read and write them (null for none).
final case class BinarySlotDef(action: String, read: String, write: String)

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
    run(c.op, c.select, withTransfer(ctrl, transfer))
    transfer.get("bytes") match {
      case b: Array[Byte] => b
      case _ => Array.emptyByteArray
    }
  }

  // Sends a source as the slot's body; resolves to the entity.
  def put(source: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): E = {
    val c = call("write")
    val f = feature(null)
    if (f != null) return f.put(c, source, opts, ctrl).asInstanceOf[E]
    val transfer = new LinkedHashMap[String, Object]()
    transfer.put("slot", slot)
    transfer.put("direction", "write")
    val reqdata = new LinkedHashMap[String, Object](c.select)
    reqdata.put(Media.RawBody, source)
    run(c.op, reqdata, withTransfer(ctrl, transfer))
    entity
  }

  // The body as it arrives, at constant memory: an InputStream whose last
  // read verifies the length and the digest.
  def stream(opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): java.io.InputStream =
    feature("stream").stream(call("read"), opts, ctrl)

  def open(opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): java.io.InputStream =
    feature("open").stream(call("read"), opts, ctrl)

  // The body copied into an OutputStream or a callback; resolves to the entity.
  def pipe(sink: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): E =
    feature("pipe").pipe(call("read"), sink, opts, ctrl).asInstanceOf[E]

  // The body written to the caller's path; resolves to the entity.
  def save(path: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): E =
    feature("save").save(call("read"), path, opts, ctrl).asInstanceOf[E]

  // Under the server's name, once made safe; resolves to the entity.
  def saveInto(dir: Object, opts: JMap[String, Object] = null, ctrl: JMap[String, Object] = null): E =
    feature("saveInto").saveInto(call("read"), dir, opts, ctrl).asInstanceOf[E]

  // What the server said of the last completed transfer of this slot.
  def info(): JMap[String, Object] = {
    if (slotdef == null) {
      throw entctx.makeError("binary_slot_unknown", "Entity \"" + entity.getName() +
        "\" has no binary slot \"" + slot + "\".")
    }
    val f = feature(null)
    if (f == null) null else f.info(entity, slot)
  }

  // The resume token of this slot's last download kept partial, if any.
  def token(): JMap[String, Object] = {
    if (slotdef == null) {
      throw entctx.makeError("binary_slot_unknown", "Entity \"" + entity.getName() +
        "\" has no binary slot \"" + slot + "\".")
    }
    val f = feature(null)
    if (f == null) null else f.token(entity, slot)
  }

  private def feature(what: String): BinaryTransfers = {
    val f = if (entctx.client == null) null else entctx.client.binaryFeature
    if (f == null && what != null) throw inactive(what)
    f
  }

  private def call(way: String): BinaryCall = {
    val sd = direction(way)
    val select = new LinkedHashMap[String, Object]()
    if ("" != sd.action) select.put("$action", sd.action)
    new BinaryCall(entity, entctx, slot, if ("read" == way) sd.read else sd.write, select, way)
  }

  private def run(op: String, args: JMap[String, Object], ctrl: JMap[String, Object]): Object = op match {
    case "load" => entity.load(args, ctrl)
    case "create" => entity.create(args, ctrl)
    case "update" => entity.update(args, ctrl)
    case "patch" => entity.patch(args, ctrl)
    case _ => throw Helpers.unsupportedOp(op, entity.getName())
  }

  private def withTransfer(ctrl: JMap[String, Object], transfer: JMap[String, Object]): JMap[String, Object] = {
    val merged = if (ctrl == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](ctrl)
    merged.put("transfer", transfer)
    merged
  }

  private def direction(way: String): BinarySlotDef = {
    if (slotdef == null) {
      throw entctx.makeError("binary_slot_unknown", "Entity \"" + entity.getName() +
        "\" has no binary slot \"" + slot + "\".")
    }
    if (null == (if ("read" == way) slotdef.read else slotdef.write)) {
      throw entctx.makeError("binary_slot_direction", "The binary slot \"" + slot +
        "\" of entity \"" + entity.getName() + "\" cannot be " +
        (if ("read" == way) "read" else "written") + ".")
    }
    slotdef
  }

  private def inactive(what: String): SdkError =
    entctx.makeError("binary_feature_inactive", "The binary slot \"" + slot +
      "\" of entity \"" + entity.getName() + "\" cannot " +
      (if ("a range" == what) "read a range" else what) +
      " without the binary feature; in core it answers bytes() and put().")
}
