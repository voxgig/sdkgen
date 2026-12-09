package KOTLINPACKAGE.feature.binary.plugin.session_tus

import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.Transfer

// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.
private const val TUS_VERSION = "1.0.0"

private const val APPEND_TYPE = "application/offset+octet-stream"

/** The binary feature's session-tus plugin: upload sessions in tus 1.0.0. */
class TusPlugin : BinaryFeature.Dialect {

  override val name: String = "session-tus"

  override val dialect: String = "tus"

  override val revision: String = "tus 1.0.0"

  override fun offsetHeaders(): Map<String, String> = linkedMapOf("tus-resumable" to TUS_VERSION)

  override fun appendHeaders(offset: Long, length: Long, last: Boolean): Map<String, String> =
    linkedMapOf("tus-resumable" to TUS_VERSION, "upload-offset" to offset.toString(),
      "content-type" to APPEND_TYPE)

  // Digits only.
  override fun offsetOf(headers: Map<String, String>): Long =
    Transfer.headerInteger(headers, "upload-offset")

  override fun sizeOf(headers: Map<String, String>): Long =
    Transfer.headerInteger(headers, "upload-length")
}

val binarySessionTus: BinaryFeature.Dialect = TusPlugin()
