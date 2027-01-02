package KOTLINPACKAGE.core

import java.io.InputStream

import KOTLINPACKAGE.utility.Filed

/**
 * The active binary feature, as a client holds it: every handle call is
 * delegated to it, and the client's source constructors beyond bytes ask it.
 */
interface BinaryDelegate {

  /** A file at a link as the feature knows it. Its URL is a secret. */
  interface Far : BinaryFar {
    val url: String
  }

  /**
   * One handle call: the entity or the file at a link, its slot, the operation
   * and its selector. `filed` is set where a link moves the bytes, and names
   * the call that would move them directly; `parts` marks one of an upload in
   * parts.
   */
  class Call(
    val entity: SdkEntity?,
    val far: Far?,
    private val context: Context?,
    val slot: String,
    val op: String,
    val select: Map<String, Any?>,
    val direction: String,
    val filed: Filed? = null,
    val parts: Boolean = false,
  ) {
    /** There wherever a feature is, which alone asks for it. */
    val entctx: Context get() = this.context!!

    /** Whose bytes the call moves, and what is kept of them is kept for. */
    val owner: Any get() = this.far ?: this.entity!!

    val name: String get() = if (this.far == null) this.entity!!.name else "link"

    val match: Any? get() = if (this.far == null) this.entity!!.match() else mapOf<String, Any?>()

    /** One run of the entity's own operation for this call. */
    fun run(arg: Map<String, Any?>, ctrl: MutableMap<String, Any?>?): Any? =
      run(this.entity!!, this.op, LinkedHashMap(arg), ctrl)
  }

  /**
   * An upload session entity: send() moves a whole source through the
   * entity's own operations; token() and resume() carry it to another process.
   */
  interface SessionEntity : SdkEntity {
    fun send(source: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): SdkEntity

    fun token(): Map<String, Any?>

    fun resume(token: Any?): SdkEntity

    /** A new instance of another entity whose operation the upload runs, or null. */
    fun sessionEntity(name: String): SdkEntity? = null
  }

  /** Files at a caller's own links, and the end of an upload session. */
  interface Links {
    fun source(ctx: Context, url: Any?, opts: Map<String, Any?>?): BinaryFar

    fun abort(ctx: Context, token: Any?, ctrl: Map<String, Any?>?)
  }

  /** The constructor of an active plugin's source kind, or null. */
  fun source(kind: String): ((Context, Any?, Map<String, Any?>?) -> BinarySourceBase)?

  /** The active plugin that moves files by links, or null. */
  fun links(): Links?

  /** What plays a session dialect's far end in the mock, or null where none speaks it at a link. */
  fun spoken(dialect: Any?): BinaryMock.SessionFar?

  /** What plays the far end of uploads in parts there, or null. */
  fun parts(): BinaryMock.PartsFar?

  fun bytes(call: Call, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): ByteArray

  fun stream(call: Call, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): InputStream

  fun pipe(call: Call, sink: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): Any

  fun save(call: Call, path: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): Any

  fun saveInto(call: Call, dir: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): Any

  fun put(call: Call, source: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): Any

  /** Where a slot's bytes move, as its link states it; none of them moves. */
  fun link(call: Call, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): Map<String, Any?>

  fun info(entity: Any, slot: String): Map<String, Any?>?

  /** What resumes the slot's last partial download or session upload, or null. */
  fun token(entity: Any, slot: String): Map<String, Any?>?

  /** A session entity's send(): `def` is the entity's session fact. */
  fun sessionSend(entity: SdkEntity, entctx: Context, def: Map<String, Any?>, source: Any?,
    opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): SdkEntity

  fun sessionToken(entity: SdkEntity, entctx: Context, def: Map<String, Any?>): Map<String, Any?>

  fun sessionResume(entity: SdkEntity, entctx: Context, def: Map<String, Any?>, token: Any?): SdkEntity

  companion object {
    /** One run of an entity's operation by its name. */
    fun run(entity: SdkEntity, op: String, arg: MutableMap<String, Any?>,
      ctrl: MutableMap<String, Any?>?): Any? = when (op) {
      "load" -> entity.load(arg, ctrl)
      "list" -> entity.list(arg, ctrl)
      "create" -> entity.create(arg, ctrl)
      "update" -> entity.update(arg, ctrl)
      "remove" -> entity.remove(arg, ctrl)
      else -> entity.patch(arg, ctrl)
    }
  }
}
