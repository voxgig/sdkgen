package SCALAPACKAGE.feature.binary

import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.core.Response
import SCALAPACKAGE.feature.BinarySessionPlugin
import SCALAPACKAGE.utility.Transfer

// "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-15
// (interop version 10): appends carry Upload-Offset and Upload-Complete, the
// last one true, and a server's Upload-Limit max-append-size bounds each.
object RufhPlugin extends BinarySessionPlugin {

  val name: String = "session-rufh"

  val dialect: String = "ietf"

  val revision: String = "draft-ietf-httpbis-resumable-upload-15"

  private val InteropVersion = "10"

  private val AppendType = "application/partial-upload"

  private val MaxAppend = "^\\s*max-append-size\\s*=\\s*(\\d+)\\s*$".r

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

  def offsetOf(headers: JMap[String, String]): Long = Transfer.headerInteger(headers, "upload-offset")

  def sizeOf(headers: JMap[String, String]): Long = Transfer.headerInteger(headers, "upload-length")

  override def signals: Boolean = true

  // Upload-Complete is a structured boolean; anything else says nothing.
  override def completeOf(headers: JMap[String, String]): java.lang.Boolean =
    Response.headerValue(headers, "upload-complete").trim match {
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
}
