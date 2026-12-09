package SCALAPACKAGE.feature.binary

import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.feature.BinarySessionPlugin
import SCALAPACKAGE.utility.Transfer

// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.
object TusPlugin extends BinarySessionPlugin {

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
}
