package KOTLINPACKAGE.utility

import java.net.URI
import java.net.URISyntaxException

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.struct.Struct

// The API's origins, and the bare request sent to any other.

private val DEFAULT_PORT = mapOf("http" to 80, "https" to 443, "ws" to 80, "wss" to 443, "ftp" to 21)

// As a URL's origin is written: the scheme and host in lower case, and the
// port where it is not the scheme's own. A URL that does not parse, and one of
// a scheme that has no origin, name none.
fun originOf(url: String?): String {
  if (null == url) {
    return ""
  }
  return try {
    val uri = URI(url.trim())
    val scheme = (uri.scheme ?: "").lowercase()
    val own = DEFAULT_PORT[scheme]
    val host = uri.host
    if (null == own || null == host) "" else scheme + "://" + host.lowercase() +
      (if (uri.port < 0 || uri.port == own) "" else ":" + uri.port)
  } catch (e: URISyntaxException) {
    ""
  }
}

// The origins a link declares for itself; the model's bn.link.origins.
fun linkOrigins(link: Any?): List<Any?> =
  (Struct.getprop(link, "origins", null) as? List<*>)?.toList() ?: listOf()

// The API's origins: the client's base, a server the context's point declares,
// and an origin the link declares, compared by exact origin. A URL that does
// not parse, and a server still naming a variable, name none.
fun apiOrigin(ctx: Context?, url: Any?, link: Any? = null): Boolean {
  val origin = if (url is String) originOf(url) else ""
  if ("" == origin) {
    return false
  }
  val declared = mutableListOf<Any?>()
  declared.add(if (null == ctx) null else Option.option(ctx, Option.OPTION["base"]))
  val servers = Struct.getprop(ctx?.point, "servers", null)
  if (servers is List<*>) {
    for (server in servers) {
      declared.add(Struct.getprop(server, "url", null))
    }
  }
  declared.addAll(linkOrigins(link))
  return declared.any { one ->
    one is String && !one.contains('{') && !one.contains('}') && origin == originOf(one)
  }
}

// A bare request is a fetch definition whose "bare" key holds its headers as
// the transport reads them. No wrapper adds to it, signs it or answers its
// refusal with a credential; the base transport refuses it unless its headers
// still read the same, and sends that record.
fun markBare(fetchdef: MutableMap<String, Any?>): MutableMap<String, Any?> {
  fetchdef["bare"] = java.util.Collections.unmodifiableMap(headerRecord(fetchdef["headers"]) ?: linkedMapOf())
  return fetchdef
}

fun isBare(fetchdef: Any?): Boolean = (fetchdef as? Map<*, *>)?.get("bare") is Map<*, *>

// As the transport reads headers: a map, each name in lower case and the last
// of its spellings winning, a null value left unsent. A value that is not
// text, or a container that is not a map, cannot be read.
internal fun headerRecord(headers: Any?): LinkedHashMap<String, Any?>? {
  val out = linkedMapOf<String, Any?>()
  if (null == headers) {
    return out
  }
  if (headers !is Map<*, *>) {
    return null
  }
  for ((name, value) in headers) {
    if (null != value && value !is String) {
      return null
    }
    if (null != value) {
      out[name.toString().lowercase()] = value
    }
  }
  return out
}

fun bareRefusal(ctx: Context, fetchdef: Map<String, Any?>): SdkError? {
  val built = fetchdef["bare"] as Map<*, *>
  val now = headerRecord(fetchdef["headers"])
    ?: return ctx.makeError("binary_link_refused",
      "a request to another origin carries headers that cannot be read")
  val names = (built.keys.map { it.toString() } + now.keys)
    .filter { built[it] != now[it] }.toSortedSet()
  return if (names.isEmpty()) null else ctx.makeError("binary_link_refused",
    "a request to another origin had its headers changed after it was built: " +
      names.joinToString(", "))
}
