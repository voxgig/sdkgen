package KOTLINPACKAGE.feature.binary.plugin.session_rufh

import KOTLINPACKAGE.core.BinaryMock
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.Transfer

// "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
// (interop version 11): appends carry Upload-Offset and Upload-Complete, the
// last one true, and a server's Upload-Limit max-append-size bounds each.
private const val REVISION = "draft-ietf-httpbis-resumable-upload-16"

private const val INTEROP_VERSION = "11"

private const val APPEND_TYPE = "application/partial-upload"

private val MAX_APPEND = Regex("^\\s*max-append-size\\s*=\\s*(\\d+)\\s*(?:;.*)?$")

// A header's value without the parameters a structured field may carry.
private fun bareItem(headers: Map<String, String>, name: String): String =
  (headers[name] ?: "").substringBefore(';').trim()

private fun integerOf(headers: Map<String, String>, name: String): Long =
  Transfer.headerInteger(mapOf(name to bareItem(headers, name)), name)

/** The binary feature's session-rufh plugin: upload sessions in the IETF draft. */
class RufhPlugin : BinaryFeature.Dialect, BinaryFeature.LinkDialect {

  override val name: String = "session-rufh"

  override val dialect: String = "ietf"

  override val revision: String = REVISION

  override val signals: Boolean = true

  override fun offsetHeaders(): Map<String, String> =
    linkedMapOf("upload-draft-interop-version" to INTEROP_VERSION)

  override fun appendHeaders(offset: Long, length: Long, last: Boolean): Map<String, String> =
    linkedMapOf("upload-draft-interop-version" to INTEROP_VERSION,
      "upload-offset" to offset.toString(), "upload-complete" to (if (last) "?1" else "?0"),
      "content-type" to APPEND_TYPE)

  // Digits only.
  override fun offsetOf(headers: Map<String, String>): Long =
    integerOf(headers, "upload-offset")

  override fun sizeOf(headers: Map<String, String>): Long =
    integerOf(headers, "upload-length")

  // Upload-Limit is a structured dictionary; only max-append-size bounds an append.
  override fun limitOf(headers: Map<String, String>): Long? {
    for (item in (headers["upload-limit"] ?: "").split(",")) {
      val m = MAX_APPEND.matchEntire(item) ?: continue
      val n = m.groupValues[1].trimStart('0')
      if (n.isNotEmpty() && n.length <= 16 && n.toLong() <= 9007199254740991L) return n.toLong()
    }
    return null
  }

  // Upload-Complete is a structured boolean; anything else says nothing.
  override fun completeOf(headers: Map<String, String>): Boolean? =
    when (bareItem(headers, "upload-complete")) {
      "?1" -> true
      "?0" -> false
      else -> null
    }

  override fun offset(size: Long?) = BinaryFeature.Asked("HEAD", offsetHeaders())

  override fun append(offset: Long, length: Long, size: Long?, last: Boolean) =
    BinaryFeature.Asked("PATCH", appendHeaders(offset, length, last))

  override fun abandon() = BinaryFeature.Asked("DELETE", offsetHeaders())

  override fun told(answer: BinaryFeature.Answer): BinaryFeature.Told {
    val headers = answer.headers
    return BinaryFeature.Told(offsetOf(headers), sizeOf(headers), limitOf(headers) ?: -1L,
      completeOf(headers))
  }

  override fun farAsked(method: String, headers: Map<String, String>): BinaryMock.Asked =
    if ("PATCH" == method) BinaryMock.Asked("append", offsetOf(headers))
    else BinaryMock.Asked(if ("HEAD" == method) "offset" else "abandon", -1)

  override fun farAnswer(held: BinaryMock.Held): BinaryMock.Answer {
    val headers = LinkedHashMap<String, Any?>(offsetHeaders())
    if ("abandon" != held.phase) {
      headers["upload-offset"] = held.offset.toString()
      headers["upload-complete"] = if (held.complete) "?1" else "?0"
    }
    if ("offset" == held.phase && held.size != null) {
      headers["upload-length"] = held.size.toString()
    }
    return BinaryMock.Answer(if ("append" == held.phase && held.complete) 200 else 204, headers)
  }
}

val binarySessionRufh: BinaryFeature.Dialect = RufhPlugin()
