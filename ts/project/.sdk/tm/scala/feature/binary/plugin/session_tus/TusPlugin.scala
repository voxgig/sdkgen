package SCALAPACKAGE.feature.binary

import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.core.BinaryMock
import SCALAPACKAGE.feature.{BinaryAnswer, BinaryAsked, BinaryLinkDialect, BinarySessionPlugin, BinaryTold}
import SCALAPACKAGE.utility.Transfer

// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.
object TusPlugin extends BinarySessionPlugin with BinaryLinkDialect {

  val name: String = "session-tus"

  val dialect: String = "tus"

  val revision: String = "tus 1.0.0"

  private val TusVersion = "1.0.0"

  private val AppendType = "application/offset+octet-stream"

  def offsetHeaders(): JMap[String, String] = {
    val out = new LinkedHashMap[String, String]()
    out.put("tus-resumable", TusVersion)
    out
  }

  def appendHeaders(offset: Long, length: Long, last: Boolean): JMap[String, String] = {
    val out = offsetHeaders()
    out.put("upload-offset", String.valueOf(offset))
    out.put("content-type", AppendType)
    out
  }

  def offsetOf(headers: JMap[String, String]): Long = Transfer.headerInteger(headers, "upload-offset")

  def sizeOf(headers: JMap[String, String]): Long = Transfer.headerInteger(headers, "upload-length")

  def offset(size: Long): BinaryAsked = new BinaryAsked("HEAD", offsetHeaders())

  def append(offset: Long, length: Long, size: Long, last: Boolean): BinaryAsked =
    new BinaryAsked("PATCH", appendHeaders(offset, length, last))

  def abandon(): BinaryAsked = new BinaryAsked("DELETE", offsetHeaders())

  def told(answer: BinaryAnswer): BinaryTold = new BinaryTold(offsetOf(answer.headers), sizeOf(answer.headers))

  def farAsked(method: String, headers: JMap[String, String]): BinaryMock.Asked =
    if ("PATCH" == method) new BinaryMock.Asked("append", offsetOf(headers))
    else new BinaryMock.Asked(if ("HEAD" == method) "offset" else "abandon")

  def farAnswer(held: BinaryMock.Held): BinaryMock.Answer = {
    val headers = new LinkedHashMap[String, Object](offsetHeaders())
    if ("abandon" != held.phase) headers.put("upload-offset", String.valueOf(held.offset))
    val asked = "offset" == held.phase
    if (asked && 0 <= held.size) headers.put("upload-length", String.valueOf(held.size))
    new BinaryMock.Answer(if (asked) 200 else 204, headers)
  }
}
