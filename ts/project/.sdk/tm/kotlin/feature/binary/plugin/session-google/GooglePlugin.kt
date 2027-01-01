package KOTLINPACKAGE.feature.binary.plugin.session_google

import KOTLINPACKAGE.core.BinaryMock
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.Transfer

private const val PARTIAL = 308

// Each append but the last is a multiple of this.
private const val GRAIN = 262144L

private val RANGE = Regex("\\s*bytes=0-(\\d+)\\s*", RegexOption.IGNORE_CASE)

private val START = Regex("bytes (\\d+)-.*")

/**
 * Google's resumable upload: ranges put to the URL that opening one answers. Its
 * status says whether the file is there, and a header how much of it is until then.
 */
class GooglePlugin : BinaryFeature.LinkDialect {

  override val name: String = "session-google"

  override val dialect: String = "google"

  override val revision: String = "google resumable upload"

  override val signals: Boolean = true

  override val grain: Long = GRAIN

  override val sized: Boolean = true

  override fun partial(status: Int): Boolean = PARTIAL == status

  override fun offset(size: Long?) = BinaryFeature.Asked("PUT",
    mapOf("content-length" to "0", "content-range" to "bytes */$size"))

  override fun append(offset: Long, length: Long, size: Long?, last: Boolean) =
    BinaryFeature.Asked("PUT", mapOf("content-range" to
      "bytes " + (if (0L == length) "*" else "$offset-${offset + length - 1}") + "/$size"))

  override fun abandon() = BinaryFeature.Asked("DELETE", mapOf("content-length" to "0"))

  // How many bytes are held: none where the answer names no range.
  private fun offsetOf(headers: Map<String, String>): Long {
    val range = Response.headerValue(headers, "range")
    val last = RANGE.matchEntire(range)
      ?.let { Transfer.headerInteger(mapOf("at" to it.groupValues[1]), "at") } ?: Transfer.UNFIT
    return if (range.isEmpty()) 0L else if (last < 0) Transfer.UNFIT else last + 1
  }

  override fun told(answer: BinaryFeature.Answer): BinaryFeature.Told = when (answer.status) {
    PARTIAL -> BinaryFeature.Told(offsetOf(answer.headers), complete = false)
    200, 201 -> BinaryFeature.Told(if ("offset" == answer.phase) answer.size!! else -1L, complete = true)
    else -> BinaryFeature.Told()
  }

  override fun farAsked(method: String, headers: Map<String, String>): BinaryMock.Asked {
    val range = Response.headerValue(headers, "content-range")
    val start = START.matchEntire(range)
    return when {
      "DELETE" == method -> BinaryMock.Asked("abandon", -1)
      start != null -> BinaryMock.Asked("append", start.groupValues[1].toLong())
      range.endsWith("/0") -> BinaryMock.Asked("append", 0)
      else -> BinaryMock.Asked("offset", -1)
    }
  }

  override fun farAnswer(held: BinaryMock.Held): BinaryMock.Answer = when {
    "abandon" == held.phase -> BinaryMock.Answer(499, mapOf())
    held.complete -> BinaryMock.Answer(200, mapOf(), held.record)
    else -> BinaryMock.Answer(PARTIAL,
      if (0L == held.offset) mapOf() else mapOf("range" to "bytes=0-${held.offset - 1}"))
  }
}

val binarySessionGoogle: BinaryFeature.LinkDialect = GooglePlugin()
