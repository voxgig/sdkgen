package KOTLINPACKAGE.utility.codec

import java.io.InputStream

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.Filed
import KOTLINPACKAGE.utility.Sources

/** An entity's named bytes, reached through its binary(slot). */
object HandleCodec {

  private const val RAW_BODY = "\$body"

  private val WRITES = listOf("create", "update", "patch")

  /**
   * The operation that hands out a link to a slot's bytes. `session` names the
   * kinds of upload session that the link to a write can open, null for none.
   */
  class LinkDef(val op: String, val action: String?, val session: List<String>?)

  /**
   * A slot the entity component derived from the model: the action whose
   * points move its bytes ("" for the entity's own), the operations that read
   * and write them (null where the slot has none), the most bytes that write
   * takes, and, by direction, the links to them.
   */
  class SlotDef @JvmOverloads constructor(val action: String, val read: String?, val write: String?,
    val max: Long? = null, val link: Map<String, LinkDef> = mapOf()) {

    fun op(way: String): String? = if ("read" == way) this.read else this.write
  }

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
      call.run(call.select, withTransfer(ctrl, transfer))
      return transfer["bytes"] as? ByteArray ?: ByteArray(0)
    }

    // Sends a source as the slot's body, or the rest of it to the upload session
    // of the token given as `resume`; resolves to the entity.
    fun put(source: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null):
      SdkEntity {
      val call = if (opts?.get("resume") == null) call("write", source, opts) else resumed()
      val feature = feature(null)
      if (feature != null) {
        feature.put(call, source, opts, ctrl)
        return this.entity
      }
      val transfer = linkedMapOf<String, Any?>("slot" to this.slot, "direction" to "write")
      call.run(call.select + (RAW_BODY to source), withTransfer(ctrl, transfer))
      return this.entity
    }

    // Where the slot's bytes move, for a caller that moves them itself: a
    // capability, so a secret. The entity's record is left as it is.
    fun link(way: String?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null):
      Map<String, Any?> {
      val call = linked(way)
      return feature("link")!!.link(call, opts, ctrl)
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
      known()
      return feature(null)?.info(this.entity, this.slot)
    }

    // What resumes this slot's last partial download or session upload: a secret.
    fun token(): Map<String, Any?>? {
      known()
      return feature(null)?.token(this.entity, this.slot)
    }

    private fun feature(what: String?): BinaryDelegate? {
      val feature = this.entctx?.client?.binaryFeature
      if (feature == null && what != null) throw inactive(what)
      return feature
    }

    private fun call(way: String, source: Any? = null, opts: Map<String, Any?>? = null):
      BinaryDelegate.Call {
      val def = known()
      val op = def.op(way)
      if (def.link[way] != null && (op == null || over(def, source, opts))) return linked(way)
      return of(way, op ?: throw refused(way, "."), def.action, null)
    }

    private fun resumed(): BinaryDelegate.Call {
      val def = known()
      val link = def.link["write"]
      if (link?.session == null && (def.write != null || link != null)) {
        throw error("binary_resume_invalid", "The binary slot \"" + this.slot + "\" of entity \"" +
          this.entity.name + "\" is not written in an upload session, so no token resumes a " +
          "write of it.")
      }
      return linked("write")
    }

    // More than the direct write takes, which goes by the link where this SDK can.
    private fun over(def: SlotDef, source: Any?, opts: Map<String, Any?>?): Boolean {
      if (def.max == null) return false
      val known = Sources.asSource(source)?.size?.takeIf { 0 <= it }
      val size: Number? = known
        ?: if (def.link["write"]?.session == null) null else opts?.get("size") as? Number
      return size != null && def.max < size.toDouble() && links()
    }

    private fun links(): Boolean = feature(null)?.links() != null

    // The call that gets the slot's link, filed as the one it stands for.
    private fun linked(way: String?): BinaryDelegate.Call {
      val def = known()
      val link = way?.let { def.link[it] } ?: throw refused(way, " by a link.")
      if (!links()) throw unlinked(way)
      val writes = if (link.op in WRITES) link.op else "update"
      return of(way, link.op, link.action,
        Filed(def.op(way) ?: if ("read" == way) "load" else writes, this.slot.ifEmpty { null }))
    }

    private fun of(way: String, op: String, action: String?, filed: Filed?): BinaryDelegate.Call =
      BinaryDelegate.Call(this.entity, null, this.entctx, this.slot, op,
        if (action.isNullOrEmpty()) mapOf() else mapOf("\$action" to action), way, filed)

    private fun withTransfer(ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>) =
      LinkedHashMap<String, Any?>(ctrl ?: mapOf()).also { it["transfer"] = transfer }

    private fun known(): SlotDef = this.def ?: throw error("binary_slot_unknown", "Entity \"" +
      this.entity.name + "\" has no binary slot \"" + this.slot + "\".")

    private fun refused(way: String?, why: String): SdkError = error("binary_slot_direction",
      "The binary slot \"" + this.slot + "\" of entity \"" + this.entity.name + "\" cannot be " +
        (if ("read" == way) "read" else "written") + why)

    private fun unlinked(way: String): SdkError = error("binary_feature_inactive",
      "The binary slot \"" + this.slot + "\" of entity \"" + this.entity.name + "\" is " +
        (if ("read" == way) "read" else "written") + " by a link: that needs the binary " +
        "feature's indirect plugin, which this SDK does not have active.")

    private fun inactive(what: String): SdkError = error("binary_feature_inactive",
      "The binary slot \"" + this.slot + "\" of entity \"" + this.entity.name + "\" cannot " +
        what + " without the binary feature; in core it answers bytes() and put().")

    private fun error(code: String, msg: String): SdkError =
      this.entctx?.makeError(code, msg) ?: SdkError(code, msg, null)
  }
}
