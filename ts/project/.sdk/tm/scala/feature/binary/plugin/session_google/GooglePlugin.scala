package SCALAPACKAGE.feature.binary

import java.util.{Map => JMap}
import SCALAPACKAGE.core.{BinaryMock, Response}
import SCALAPACKAGE.feature.{BinaryAnswer, BinaryAsked, BinaryLinkDialect, BinaryTold}
import SCALAPACKAGE.utility.Transfer

// Google's resumable upload: ranges put to the URL that opening one answers. Its
// status says whether the file is there, and a header how much of it is until then.
object GooglePlugin extends BinaryLinkDialect {

  val name: String = "session-google"

  val dialect: String = "google"

  val revision: String = "google resumable upload"

  private val Partial = 308

  private val Range = "(?i)\\s*bytes=0-(\\d+)\\s*".r

  private val Start = "bytes (\\d+)-.*".r

  override def signals: Boolean = true

  override def grain: Long = 262144L

  override def sized: Boolean = true

  override def partial(status: Int): Boolean = Partial == status

  def offset(size: Long): BinaryAsked =
    new BinaryAsked("PUT", JMap.of("content-length", "0", "content-range", "bytes */" + size))

  def append(offset: Long, length: Long, size: Long, last: Boolean): BinaryAsked =
    new BinaryAsked("PUT", JMap.of("content-range",
      "bytes " + (if (0L == length) "*" else offset + "-" + (offset + length - 1)) + "/" + size))

  def abandon(): BinaryAsked = new BinaryAsked("DELETE", JMap.of("content-length", "0"))

  // How many bytes are held: none where the answer names no range.
  private def offsetOf(headers: JMap[String, String]): Long = Response.headerValue(headers, "range") match {
    case "" => 0L
    case Range(digits) =>
      val last = Transfer.digitsLong(digits)
      if (last < 0) Transfer.Unfit else last + 1
    case _ => Transfer.Unfit
  }

  def told(answer: BinaryAnswer): BinaryTold = answer.status match {
    case Partial => new BinaryTold(offsetOf(answer.headers), complete = java.lang.Boolean.FALSE)
    case 200 | 201 =>
      new BinaryTold(if ("offset" == answer.phase) answer.size else Transfer.Undeclared, complete = java.lang.Boolean.TRUE)
    case _ => new BinaryTold()
  }

  def farAsked(method: String, headers: JMap[String, String]): BinaryMock.Asked =
    Response.headerValue(headers, "content-range") match {
      case _ if "DELETE" == method => new BinaryMock.Asked("abandon")
      case Start(digits) => new BinaryMock.Asked("append", Transfer.digitsLong(digits))
      case range => if (range.endsWith("/0")) new BinaryMock.Asked("append", 0L) else new BinaryMock.Asked("offset")
    }

  def farAnswer(held: BinaryMock.Held): BinaryMock.Answer =
    if ("abandon" == held.phase) new BinaryMock.Answer(499)
    else if (held.complete) new BinaryMock.Answer(200, json = held.record)
    else new BinaryMock.Answer(Partial, if (0L == held.offset) JMap.of()
      else JMap.of("range", "bytes=0-" + (held.offset - 1)))
}
