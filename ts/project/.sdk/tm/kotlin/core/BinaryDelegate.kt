package KOTLINPACKAGE.core

import java.io.InputStream

/**
 * The active binary feature, as a client holds it: every handle call is
 * delegated to it, and the client's source constructors beyond bytes ask it.
 */
interface BinaryDelegate {

  /** One handle call: the entity, its slot, the operation and its selector. */
  data class Call(
    val entity: SdkEntity,
    val entctx: Context?,
    val slot: String,
    val op: String,
    val select: Map<String, Any?>,
    val direction: String,
  ) {
    /** One run of the entity's own operation for this call. */
    fun run(arg: MutableMap<String, Any?>, ctrl: MutableMap<String, Any?>?): Any? = when (this.op) {
      "load" -> this.entity.load(arg, ctrl)
      "create" -> this.entity.create(arg, ctrl)
      "update" -> this.entity.update(arg, ctrl)
      else -> this.entity.patch(arg, ctrl)
    }
  }

  /**
   * An upload session entity: send() moves a whole source through the
   * entity's own operations; token() and resume() carry it to another process.
   */
  interface SessionEntity : SdkEntity {
    fun send(source: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): SdkEntity

    fun token(): Map<String, Any?>

    fun resume(token: Any?): SdkEntity
  }

  /** The constructor of an active plugin's source kind, or null. */
  fun source(kind: String): ((Context, Any?, Map<String, Any?>?) -> BinarySourceBase)?

  fun bytes(call: Call, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): ByteArray

  fun stream(call: Call, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): InputStream

  fun pipe(call: Call, sink: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): Any?

  fun save(call: Call, path: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): Any?

  fun saveInto(call: Call, dir: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): Any?

  fun put(call: Call, source: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): Any?

  fun info(entity: Any, slot: String): Map<String, Any?>?

  /** The resume token of the slot's last kept partial, or null. */
  fun token(entity: Any, slot: String): Map<String, Any?>?

  /** A session entity's send(): `def` is the entity's session fact. */
  fun sessionSend(entity: SdkEntity, entctx: Context, def: Map<String, Any?>, source: Any?,
    opts: Map<String, Any?>?, ctrl: Map<String, Any?>?)

  fun sessionToken(entity: SdkEntity, entctx: Context, def: Map<String, Any?>): Map<String, Any?>

  fun sessionResume(entity: SdkEntity, entctx: Context, def: Map<String, Any?>, token: Any?): SdkEntity
}
