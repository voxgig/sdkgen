package SCALAPACKAGE.core

import java.util.{List => JList, Map => JMap}

// The mock of test mode as the binary feature's plugins see it, and the far
// ends that they play in it. The mock itself knows no dialect.
trait BinaryMock {

  // The records of an entity by id, which a far end may change.
  def records(entity: String): JMap[String, Object]

  // The parts of each upload, by a key of the far end's own: null once it has ended.
  def parts: JMap[String, JList[JMap[String, Object]]]

  def respond(ctx: Context, status: Int, data: Object, extra: JMap[String, Object]): JMap[String, Object]

  // Puts the links that a point hands out into a record, and gives those of its headers.
  def linked(ctx: Context, answer: Object): JMap[String, Object]

  // The file that a write carries, or null where its form has none of that field.
  def sent(fetchdef: JMap[String, Object], body: Array[Byte], field: String): BinaryMock.Sent

  // Makes bytes the file of a slot.
  def store(entity: String, id: Object, slot: String, data: Array[Byte]): Unit
}

object BinaryMock {

  // The far end of an upload session at a link.
  trait SessionFar {
    // Whether the dialect says completion itself.
    def signals: Boolean = false

    def farAsked(method: String, headers: JMap[String, String]): Asked

    def farAnswer(held: Held): Answer
  }

  // What a request asks: a phase is `offset`, `append` or `abandon`.
  final class Asked(val phase: String, val offset: Long = -1L)

  // A session as it stands when its far end answers: its size is -1 where that
  // is not known, and `record` is what one that is complete answers with.
  final class Held(val phase: String, val offset: Long, val size: Long, val complete: Boolean,
    val expires: String, val record: Object)

  final class Answer(val status: Int, val headers: JMap[String, Object] = java.util.Map.of(),
    val json: Object = null)

  // The far end of uploads in parts.
  trait PartsFar {
    // Null where the call is none of an upload's.
    def answer(mock: BinaryMock, ctx: Context, fetchdef: JMap[String, Object], body: Array[Byte]): Told

    // A create made a record.
    def opened(mock: BinaryMock, ctx: Context, record: JMap[String, Object]): Unit

    // The headers that answer the bytes of a part at its link: null where they are of none.
    def takes(mock: BinaryMock, ctx: Context, sent: Sent): JMap[String, Object]
  }

  // An answer. Null in it asks for the request's body first.
  final class Told(val answer: JMap[String, Object])

  final class Sent(val data: Array[Byte], val mediaType: String, val etag: String)
}
