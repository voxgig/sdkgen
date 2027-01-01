package KOTLINPACKAGE.feature.binary.plugin.session_tus

import KOTLINPACKAGE.core.BinaryMock
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.Transfer

// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.
private const val TUS_VERSION = "1.0.0"

private const val APPEND_TYPE = "application/offset+octet-stream"

/** The binary feature's session-tus plugin: upload sessions in tus 1.0.0. */
class TusPlugin : BinaryFeature.Dialect, BinaryFeature.LinkDialect {

  override val name: String = "session-tus"

  override val dialect: String = "tus"

  override val revision: String = "tus 1.0.0"

  override val signals: Boolean = false

  override fun offsetHeaders(): Map<String, String> = linkedMapOf("tus-resumable" to TUS_VERSION)

  override fun appendHeaders(offset: Long, length: Long, last: Boolean): Map<String, String> =
    linkedMapOf("tus-resumable" to TUS_VERSION, "upload-offset" to offset.toString(),
      "content-type" to APPEND_TYPE)

  // Digits only.
  override fun offsetOf(headers: Map<String, String>): Long =
    Transfer.headerInteger(headers, "upload-offset")

  override fun sizeOf(headers: Map<String, String>): Long =
    Transfer.headerInteger(headers, "upload-length")

  override fun offset(size: Long?) = BinaryFeature.Asked("HEAD", offsetHeaders())

  override fun append(offset: Long, length: Long, size: Long?, last: Boolean) =
    BinaryFeature.Asked("PATCH", appendHeaders(offset, length, last))

  override fun abandon() = BinaryFeature.Asked("DELETE", offsetHeaders())

  override fun told(answer: BinaryFeature.Answer) =
    BinaryFeature.Told(offsetOf(answer.headers), sizeOf(answer.headers))

  override fun farAsked(method: String, headers: Map<String, String>): BinaryMock.Asked =
    if ("PATCH" == method) BinaryMock.Asked("append", offsetOf(headers))
    else BinaryMock.Asked(if ("HEAD" == method) "offset" else "abandon", -1)

  override fun farAnswer(held: BinaryMock.Held): BinaryMock.Answer {
    val headers = LinkedHashMap<String, Any?>(offsetHeaders())
    if ("abandon" != held.phase) headers["upload-offset"] = held.offset.toString()
    val asked = "offset" == held.phase
    if (asked && held.size != null) headers["upload-length"] = held.size.toString()
    return BinaryMock.Answer(if (asked) 200 else 204, headers)
  }
}

val binarySessionTus: BinaryFeature.Dialect = TusPlugin()
