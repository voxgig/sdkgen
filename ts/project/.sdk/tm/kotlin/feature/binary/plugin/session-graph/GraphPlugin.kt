package KOTLINPACKAGE.feature.binary.plugin.session_graph

import KOTLINPACKAGE.core.BinaryMock
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.Transfer

// Each append but the last is a multiple of this, and each is under 60 MiB.
private const val GRAIN = 327680L

private val RANGE = Regex("\\s*(\\d+)\\s*-\\s*\\d*\\s*")

/**
 * Microsoft Graph's upload session: ranges put to the URL that
 * createUploadSession answers, which says in JSON what it still expects.
 */
class GraphPlugin : BinaryFeature.LinkDialect {

  override val name: String = "session-graph"

  override val dialect: String = "graph"

  override val revision: String = "microsoft graph 1.0"

  override val signals: Boolean = true

  override val grain: Long = GRAIN

  override val most: Long = 191 * GRAIN

  override val empty: Boolean = false

  override val sized: Boolean = true

  override val bodied: Boolean = true

  override fun offset(size: Long?) = BinaryFeature.Asked("GET", mapOf())

  override fun append(offset: Long, length: Long, size: Long?, last: Boolean) =
    BinaryFeature.Asked("PUT",
      mapOf("content-range" to "bytes $offset-${offset + length - 1}/$size"))

  override fun abandon() = BinaryFeature.Asked("DELETE", mapOf())

  // The lowest start of the ranges a session expects: its list need not name
  // each of them. Unfit where the answer holds no list that can be read.
  private fun offsetOf(record: Any?, size: Long?): Long {
    val ranges = (record as? Map<*, *>)?.get("nextExpectedRanges") as? List<*> ?: return Transfer.UNFIT
    val starts = ranges.map { range ->
      RANGE.matchEntire(range.toString())
        ?.let { Transfer.headerInteger(mapOf("at" to it.groupValues[1]), "at") } ?: Transfer.UNFIT
    }
    return if (starts.any { it < 0 }) Transfer.UNFIT else starts.minOrNull() ?: size!!
  }

  // An offset read never completes an upload: the URL is gone once one is.
  override fun told(answer: BinaryFeature.Answer): BinaryFeature.Told = when {
    "append" == answer.phase && answer.status in 200..201 -> BinaryFeature.Told(complete = true)
    answer.status !in 200..299 -> BinaryFeature.Told()
    else -> BinaryFeature.Told(offsetOf(answer.record, answer.size), complete = false,
      expires = (answer.record as? Map<*, *>)?.get("expirationDateTime"))
  }

  override fun farAsked(method: String, headers: Map<String, String>): BinaryMock.Asked = when (method) {
    "GET" -> BinaryMock.Asked("offset", -1)
    "DELETE" -> BinaryMock.Asked("abandon", -1)
    else -> BinaryMock.Asked("append",
      Transfer.contentRange(Response.headerValue(headers, "content-range"))!![0])
  }

  override fun farAnswer(held: BinaryMock.Held): BinaryMock.Answer {
    val append = "append" == held.phase
    return when {
      "abandon" == held.phase -> BinaryMock.Answer(204, mapOf())
      held.complete -> BinaryMock.Answer(if (append) 201 else 404, mapOf(), if (append) held.record else null)
      else -> BinaryMock.Answer(if (append) 202 else 200, mapOf(), linkedMapOf(
        "expirationDateTime" to held.expires, "nextExpectedRanges" to listOf("${held.offset}-")))
    }
  }
}

val binarySessionGraph: BinaryFeature.LinkDialect = GraphPlugin()
