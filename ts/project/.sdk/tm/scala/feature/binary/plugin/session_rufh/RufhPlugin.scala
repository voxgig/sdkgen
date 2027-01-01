package SCALAPACKAGE.feature.binary

import java.util.{Collections, LinkedHashMap, Map => JMap}
import SCALAPACKAGE.core.{BinaryMock, Response}
import SCALAPACKAGE.feature.{BinaryAnswer, BinaryAsked, BinaryLinkDialect, BinarySessionPlugin, BinaryTold}
import SCALAPACKAGE.utility.Transfer

// "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
// (interop version 11): appends carry Upload-Offset and Upload-Complete, the
// last one true, and a server's Upload-Limit max-append-size bounds each.
object RufhPlugin extends BinarySessionPlugin with BinaryLinkDialect {

  val name: String = "session-rufh"

  val dialect: String = "ietf"

  val revision: String = "draft-ietf-httpbis-resumable-upload-16"

  private val InteropVersion = "11"

  private val AppendType = "application/partial-upload"

  private val MaxAppend = "^\\s*max-append-size\\s*=\\s*(\\d+)\\s*(?:;.*)?$".r

  // A header's value without the parameters a structured field may carry.
  private def bareItem(headers: JMap[String, String], name: String): String =
    Response.headerValue(headers, name).takeWhile(_ != ';').trim

  private def integerOf(headers: JMap[String, String], name: String): Long =
    Transfer.headerInteger(Collections.singletonMap(name, bareItem(headers, name)), name)

  def offsetHeaders(): JMap[String, String] = {
    val out = new LinkedHashMap[String, String]()
    out.put("upload-draft-interop-version", InteropVersion)
    out
  }

  def appendHeaders(offset: Long, length: Long, last: Boolean): JMap[String, String] = {
    val out = offsetHeaders()
    out.put("upload-offset", String.valueOf(offset))
    out.put("upload-complete", if (last) "?1" else "?0")
    out.put("content-type", AppendType)
    out
  }

  def offsetOf(headers: JMap[String, String]): Long = integerOf(headers, "upload-offset")

  def sizeOf(headers: JMap[String, String]): Long = integerOf(headers, "upload-length")

  override def signals: Boolean = true

  // Upload-Complete is a structured boolean; anything else says nothing.
  override def completeOf(headers: JMap[String, String]): java.lang.Boolean =
    bareItem(headers, "upload-complete") match {
      case "?1" => java.lang.Boolean.TRUE
      case "?0" => java.lang.Boolean.FALSE
      case _ => null
    }

  // Upload-Limit is a structured dictionary; only max-append-size bounds an append.
  override def limitOf(headers: JMap[String, String]): Long =
    Response.headerValue(headers, "upload-limit").split(",").iterator.map {
      case MaxAppend(digits) => Transfer.digitsLong(digits)
      case _ => -1L
    }.find(0 < _).getOrElse(-1L)

  def offset(size: Long): BinaryAsked = new BinaryAsked("HEAD", offsetHeaders())

  def append(offset: Long, length: Long, size: Long, last: Boolean): BinaryAsked =
    new BinaryAsked("PATCH", appendHeaders(offset, length, last))

  def abandon(): BinaryAsked = new BinaryAsked("DELETE", offsetHeaders())

  def told(answer: BinaryAnswer): BinaryTold = {
    val headers = answer.headers
    new BinaryTold(offsetOf(headers), sizeOf(headers), limitOf(headers), completeOf(headers))
  }

  def farAsked(method: String, headers: JMap[String, String]): BinaryMock.Asked =
    if ("PATCH" == method) new BinaryMock.Asked("append", offsetOf(headers))
    else new BinaryMock.Asked(if ("HEAD" == method) "offset" else "abandon")

  def farAnswer(held: BinaryMock.Held): BinaryMock.Answer = {
    val headers = new LinkedHashMap[String, Object](offsetHeaders())
    if ("abandon" != held.phase) {
      headers.put("upload-offset", String.valueOf(held.offset))
      headers.put("upload-complete", if (held.complete) "?1" else "?0")
    }
    if ("offset" == held.phase && 0 <= held.size) headers.put("upload-length", String.valueOf(held.size))
    new BinaryMock.Answer(if ("append" == held.phase && held.complete) 200 else 204, headers)
  }
}
