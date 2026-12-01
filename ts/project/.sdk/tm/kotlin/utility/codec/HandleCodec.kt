package KOTLINPACKAGE.utility.codec

import java.io.InputStream

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError

/** An entity's named bytes, reached through its binary(slot). */
object HandleCodec {

  private const val RAW_BODY = "\$body"

  /**
   * A slot the entity component derived from the model: the action whose
   * points move its bytes ("" for the entity's own), and the operations that
   * read and write them (null where the slot has none).
   */
  data class SlotDef(val action: String, val read: String?, val write: String?)

  /**
   * Each call is one run of the entity's own operation on the slot's point;
   * in core only whole, in-memory bodies move.
   */
  class BinaryHandle(
    private val entity: SdkEntity,
    private val entctx: Context?,
    slots: Map<String, SlotDef>,
    slot: String?,
  ) {
    private val slot: String = slot ?: ""
    private val def: SlotDef? = slots[this.slot]

    val name: String get() = this.slot

    // The whole body, or one range of it, within maxBuffer.
    fun bytes(opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): ByteArray {
      val call = call("read")
      feature(null)?.let { return it.bytes(call, opts, ctrl) }
      if (opts?.get("range") != null) throw inactive("read a range")
      val transfer = linkedMapOf<String, Any?>("slot" to this.slot, "direction" to "read")
      call.run(LinkedHashMap(call.select), withTransfer(ctrl, transfer))
      return transfer["bytes"] as? ByteArray ?: ByteArray(0)
    }

    // Sends a source as the slot's body; resolves to the entity.
    fun put(source: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null):
      SdkEntity {
      val call = call("write")
      val feature = feature(null)
      if (feature != null) {
        feature.put(call, source, opts, ctrl)
        return this.entity
      }
      val transfer = linkedMapOf<String, Any?>("slot" to this.slot, "direction" to "write")
      val data = LinkedHashMap(call.select)
      data[RAW_BODY] = source
      call.run(data, withTransfer(ctrl, transfer))
      return this.entity
    }

    // The body as it arrives, at constant memory.
    fun stream(opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): InputStream {
      val call = call("read")
      return feature("stream")!!.stream(call, opts, ctrl)
    }

    fun open(opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): InputStream {
      val call = call("read")
      return feature("open")!!.stream(call, opts, ctrl)
    }

    // The body copied into an OutputStream or a (ByteArray) -> Unit; resolves to the entity.
    fun pipe(sink: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null):
      SdkEntity {
      val call = call("read")
      feature("pipe")!!.pipe(call, sink, opts, ctrl)
      return this.entity
    }

    // The body written to the caller's path (a String or a Path); resolves to the entity.
    fun save(path: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null):
      SdkEntity {
      val call = call("read")
      feature("save")!!.save(call, path, opts, ctrl)
      return this.entity
    }

    // Under the server's name, once made safe; resolves to the entity.
    fun saveInto(dir: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null):
      SdkEntity {
      val call = call("read")
      feature("saveInto")!!.saveInto(call, dir, opts, ctrl)
      return this.entity
    }

    // What the server said of the last completed transfer of this slot.
    fun info(): Map<String, Any?>? {
      if (this.def == null) {
        throw error("binary_slot_unknown", "Entity \"" + this.entity.name +
          "\" has no binary slot \"" + this.slot + "\".")
      }
      return feature(null)?.info(this.entity, this.slot)
    }

    // The resume token of this slot's last download kept partial, if any.
    fun token(): Map<String, Any?>? {
      if (this.def == null) {
        throw error("binary_slot_unknown", "Entity \"" + this.entity.name +
          "\" has no binary slot \"" + this.slot + "\".")
      }
      return feature(null)?.token(this.entity, this.slot)
    }

    private fun feature(what: String?): BinaryDelegate? {
      val feature = this.entctx?.client?.binaryFeature
      if (feature == null && what != null) throw inactive(what)
      return feature
    }

    private fun call(way: String): BinaryDelegate.Call {
      val found = direction(way)
      val select = if ("" == found.action) mapOf() else mapOf("\$action" to found.action)
      return BinaryDelegate.Call(this.entity, this.entctx, this.slot,
        (if ("read" == way) found.read else found.write)!!, select, way)
    }

    private fun withTransfer(ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>) =
      LinkedHashMap<String, Any?>(ctrl ?: mapOf()).also { it["transfer"] = transfer }

    private fun direction(way: String): SlotDef {
      val found = this.def ?: throw error("binary_slot_unknown", "Entity \"" +
        this.entity.name + "\" has no binary slot \"" + this.slot + "\".")
      if ((if ("read" == way) found.read else found.write) == null) {
        throw error("binary_slot_direction", "The binary slot \"" + this.slot +
          "\" of entity \"" + this.entity.name + "\" cannot be " +
          (if ("read" == way) "read" else "written") + ".")
      }
      return found
    }

    private fun inactive(what: String): SdkError = error("binary_feature_inactive",
      "The binary slot \"" + this.slot + "\" of entity \"" + this.entity.name + "\" cannot " +
        what + " without the binary feature; in core it answers bytes() and put().")

    private fun error(code: String, msg: String): SdkError =
      this.entctx?.makeError(code, msg) ?: SdkError(code, msg, null)
  }
}
