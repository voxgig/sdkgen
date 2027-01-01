package SCALAPACKAGE.feature.binary

import java.util.{LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core.{BinaryMock, Response}
import SCALAPACKAGE.feature.{BinaryAnswer, BinaryAsked, BinaryLinkDialect, BinaryTold}
import SCALAPACKAGE.utility.Transfer
import SCALAPACKAGE.utility.struct.Struct

// Microsoft Graph's upload session: ranges put to the URL that
// createUploadSession answers, which says in JSON what it still expects.
object GraphPlugin extends BinaryLinkDialect {

  val name: String = "session-graph"

  val dialect: String = "graph"

  val revision: String = "microsoft graph 1.0"

  private val Range = "\\s*(\\d+)\\s*-\\s*\\d*\\s*".r

  override def signals: Boolean = true

  override def grain: Long = 327680L

  // Under 60 MiB.
  override def most: Long = 191 * grain

  override def empty: Boolean = false

  override def sized: Boolean = true

  override def bodied: Boolean = true

  def offset(size: Long): BinaryAsked = new BinaryAsked("GET")

  def append(offset: Long, length: Long, size: Long, last: Boolean): BinaryAsked =
    new BinaryAsked("PUT", JMap.of("content-range", "bytes " + offset + "-" + (offset + length - 1) + "/" + size))

  def abandon(): BinaryAsked = new BinaryAsked("DELETE")

  // The lowest start of the ranges a session expects: its list need not name
  // each of them. Unfit where the answer holds no list that can be read.
  private def offsetOf(record: Object, size: Long): Long = Struct.getprop(record, "nextExpectedRanges", null) match {
    case ranges: JList[_] =>
      val starts = ranges.toArray.toSeq.map(String.valueOf).map {
        case Range(digits) => Transfer.digitsLong(digits)
        case _ => Transfer.Unfit
      }
      if (starts.isEmpty) size else if (starts.exists(_ < 0)) Transfer.Unfit else starts.min
    case _ => Transfer.Unfit
  }

  // An offset read never completes an upload: the URL is gone once one is.
  def told(answer: BinaryAnswer): BinaryTold =
    if ("append" == answer.phase && (200 == answer.status || 201 == answer.status)) {
      new BinaryTold(complete = java.lang.Boolean.TRUE)
    }
    else if (answer.status < 200 || 300 <= answer.status) new BinaryTold()
    else new BinaryTold(offsetOf(answer.record, answer.size), complete = java.lang.Boolean.FALSE,
      expires = Struct.getprop(answer.record, "expirationDateTime", null))

  def farAsked(method: String, headers: JMap[String, String]): BinaryMock.Asked = method match {
    case "GET" => new BinaryMock.Asked("offset")
    case "DELETE" => new BinaryMock.Asked("abandon")
    case _ => new BinaryMock.Asked("append", Transfer.contentRange(Response.headerValue(headers, "content-range"))._1)
  }

  def farAnswer(held: BinaryMock.Held): BinaryMock.Answer = {
    val append = "append" == held.phase
    if ("abandon" == held.phase) new BinaryMock.Answer(204)
    else if (held.complete) new BinaryMock.Answer(if (append) 201 else 404, json = if (append) held.record else null)
    else {
      val json = new LinkedHashMap[String, Object]()
      json.put("expirationDateTime", held.expires)
      json.put("nextExpectedRanges", java.util.List.of(held.offset + "-"))
      new BinaryMock.Answer(if (append) 202 else 200, json = json)
    }
  }
}
