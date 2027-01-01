package KOTLINPACKAGE.core

/**
 * The mock of test mode as the binary feature's plugins see it, and the far
 * ends that they play in it. The mock itself knows no dialect.
 */
interface BinaryMock {

  /** The far end of an upload session at a link. */
  interface SessionFar {
    /** Whether the dialect says completion itself. */
    val signals: Boolean

    fun farAsked(method: String, headers: Map<String, String>): Asked

    fun farAnswer(held: Held): Answer
  }

  /** What a request asks: a phase is `offset`, `append` or `abandon`. */
  class Asked(val phase: String, val offset: Long)

  /**
   * A session as it stands when its far end answers. `record` is what one that
   * is complete answers with.
   */
  class Held(val phase: String, val offset: Long, val size: Long?, val complete: Boolean,
    val expires: String, val record: Any?)

  class Answer(val status: Int, val headers: Map<String, Any?>, val json: Any? = null)

  /** The far end of uploads in parts. */
  interface PartsFar {
    /** Null where the call is none of an upload's. */
    fun answer(mock: BinaryMock, ctx: Context, fetchdef: Map<String, Any?>?, body: ByteArray?): Told?

    /** A create made a record. */
    fun opened(mock: BinaryMock, ctx: Context, record: MutableMap<String, Any?>)

    /** The headers that answer the bytes of a part at its link: null where they are of none. */
    fun takes(mock: BinaryMock, ctx: Context, sent: Sent): Map<String, Any?>?
  }

  /** An answer. Null in it asks for the request's body first. */
  class Told(val answer: Map<String, Any?>?)

  class Sent(val data: ByteArray, val type: String?, val etag: String)

  /** The records of an entity by id, which a far end may change. */
  fun records(entity: String): MutableMap<String, Any?>

  /** The parts of each upload, by a key of the far end's own: null once it has ended. */
  val parts: MutableMap<String, MutableList<MutableMap<String, Any?>>?>

  fun respond(ctx: Context, status: Int, data: Any?, extra: Map<String, Any?>?): Map<String, Any?>

  /** Puts the links that a point hands out into a record, and gives those of its headers. */
  fun linked(ctx: Context, answer: Any?): Map<String, Any?>

  /** The file that a write carries, or null where its form has none of that field. */
  fun sent(fetchdef: Map<String, Any?>?, body: ByteArray?, field: String?): Sent?

  /** Makes bytes the file of a slot. */
  fun store(entity: String, id: Any?, slot: String, data: ByteArray)
}
