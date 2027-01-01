package KOTLINPACKAGE.utility

import java.net.URI
import java.net.URISyntaxException
import java.util.Collections

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.struct.Struct

// The API's origins, and the bare request sent to any other.

private val DEFAULT_PORT = mapOf("http" to 80, "https" to 443, "ws" to 80, "wss" to 443, "ftp" to 21)

// As a URL's origin is written: the scheme and host in lower case, and the
// port where it is not the scheme's own. A URL that does not parse, or is
// relative, names none; one of a scheme without an origin names "null".
fun originOf(url: String?): String {
  if (null == url) {
    return ""
  }
  val uri = try {
    URI(url.trim())
  } catch (e: URISyntaxException) {
    return ""
  }
  val scheme = uri.scheme?.lowercase() ?: return ""
  val own = DEFAULT_PORT[scheme]
  val host = uri.host
  if (null == own || host.isNullOrEmpty()) {
    return "null"
  }
  return scheme + "://" + host.lowercase() + (if (uri.port < 0 || uri.port == own) "" else ":" + uri.port)
}

// The origins a link declares for itself; the model's bn.link.origins.
fun linkOrigins(link: Any?): List<Any?> =
  (Struct.getprop(link, "origins", null) as? List<*>)?.toList() ?: listOf()

private val SERVER_VARIABLE = Regex("\\{([^{}]+)\\}")
// A variable that opens the URL stands for its origin, as apidef reads it.
private val ORIGIN_VARIABLE = Regex("^\\{[^{}]+\\}($|[/?#])")
private val NETWORK = Regex("^([a-z][a-z0-9+.-]*:)?//", RegexOption.IGNORE_CASE)
private val SCHEME = Regex("^[a-z][a-z0-9+.-]*:", RegexOption.IGNORE_CASE)

private fun text(value: Any?): String = value as? String ?: ""

private fun own(map: Any?, name: String): String = text((map as? Map<*, *>)?.get(name))

/** A server's URL as the client reaches it, and the variables left without a value. */
data class ServerUrl(val url: String, val missing: List<String>)

// A point's server as the client reaches it: each variable at the caller's
// value by its name, else its default, else, in test mode, a stand-in.
fun serverUrl(ctx: Context?, server: Any?): ServerUrl {
  val given = Struct.getprop(Option.option(ctx, Option.DERIVED.server), "variable", null)
  val testmode = true == Option.option(ctx, Option.DERIVED.testmode)
  val missing = mutableListOf<String>()
  val template = text(Struct.getprop(server, "template", null))
  val declared = if ("" != template) template else text(Struct.getprop(server, "url", null))
  var url = SERVER_VARIABLE.replace(declared) { found ->
    val name = found.groupValues[1]
    var value = own(given, name)
    if ("" == value) {
      value = own(Struct.getprop(server, "variables", null), name)
    }
    if ("" == value && testmode) {
      value = "test-$name"
    }
    if ("" == value) {
      missing.add(name)
      value = found.value
    }
    value
  }
  if (missing.isNotEmpty()) {
    return ServerUrl(url, missing)
  }
  if (ORIGIN_VARIABLE.containsMatchIn(declared) && !NETWORK.containsMatchIn(url) && !url.startsWith("/")) {
    url = "https://$url"
  }
  val base = text(Option.option(ctx, Option.OPTION["base"]))
  if ("" != url && !SCHEME.containsMatchIn(url) && "" != base) {
    url = resolve(base, url)
  }
  return ServerUrl(url, missing)
}

private fun resolve(base: String, ref: String): String = try {
  resolveLocation(URI.create(base), ref).toString()
} catch (e: IllegalArgumentException) {
  ref
}

// The API's origins: the client's base, a server the point declares, an
// origin the link declares, and, without a base, a direct() call's URL. A
// server with a variable left names none.
fun apiOrigin(ctx: Context?, url: Any?, link: Any? = null): Boolean {
  val origin = if (url is String) originOf(url) else ""
  if ("" == origin || "null" == origin) {
    return false
  }
  val base = if (null == ctx) null else Option.option(ctx, Option.OPTION["base"])
  val declared = mutableListOf<Any?>(base)
  val servers = Struct.getprop(ctx?.point, "servers", null)
  if (servers is List<*>) {
    for (server in servers) {
      val filled = serverUrl(ctx, server)
      if (filled.missing.isEmpty()) {
        declared.add(filled.url)
      }
    }
  }
  declared.addAll(linkOrigins(link))
  if ("" == text(base) && null != ctx) {
    declared.add(Struct.getprop(ctx.out["direct"], "path", null))
  }
  return declared.any { one ->
    one is String && !one.contains('{') && !one.contains('}') && origin == originOf(one)
  }
}

// The link whose URL a transfer is at: its definition's, else its call's.
fun linkOf(ctx: Context?, fetchdef: Any?): Any? =
  Struct.getprop(Struct.getprop(fetchdef, "transfer", null) ?: Transfer.callTransfer(ctx), "link", null)

// A bare request's "bare" key holds its URL, method and headers as built,
// and bareRequest records the same on its call, so a wrapper that rebuilds
// the definition does not lose it. No wrapper signs it or adds to it, and it
// is refused unless all three still read as built.
fun markBare(url: String, fetchdef: MutableMap<String, Any?>): MutableMap<String, Any?> {
  val record = linkedMapOf<String, Any?>(
    "url" to url,
    "method" to methodOf(fetchdef),
    "headers" to Collections.unmodifiableMap(headerRecord(fetchdef["headers"]) ?: linkedMapOf()),
  )
  fetchdef["bare"] = Collections.unmodifiableMap(record)
  return fetchdef
}

fun isBare(fetchdef: Any?): Boolean = (fetchdef as? Map<*, *>)?.get("bare") is Map<*, *>

// The client's own tls trust judges the API's origins, and where a request that
// is not bare began, as its credentials went there.
fun trustHolds(ctx: Context?, url: String, first: String, fetchdef: Any?): Boolean =
  (!isBare(fetchdef) && originOf(first) == originOf(url)) || apiOrigin(ctx, url, linkOf(ctx, fetchdef))

@Suppress("UNCHECKED_CAST")
private fun bareCalls(ctx: Context?, name: String): MutableList<Map<String, Any?>> {
  val out = ctx?.out ?: return mutableListOf()
  return synchronized(out) { (out[name] as? List<Map<String, Any?>>).orEmpty().toMutableList() }
}

// The call's bare requests under way, and the last that went to each URL. It
// may send two at once, each in a thread of its own.
internal fun bareSent(ctx: Context, record: Map<String, Any?>, over: Boolean) {
  synchronized(ctx.out) {
    val live = bareCalls(ctx, "bare")
    live.removeIf { it === record }
    if (!over) {
      live.add(record)
      val sent = bareCalls(ctx, "bared")
      sent.removeIf { it["url"] == record["url"] }
      sent.add(record)
      ctx.out["bared"] = sent
    }
    ctx.out["bare"] = live
  }
}

// The record of a bare request: its definition's, else its call's latest for the
// URL, an ended one too: an attempt given up on can still come. One to neither
// such a URL nor one of the API's origins is bare with its URL changed.
@Suppress("UNCHECKED_CAST")
fun bareOf(ctx: Context?, url: String?, fetchdef: Any?): Map<String, Any?>? {
  if (isBare(fetchdef)) {
    return (fetchdef as Map<*, *>)["bare"] as Map<String, Any?>
  }
  val live = bareCalls(ctx, "bare")
  val calls = (bareCalls(ctx, "bared") + live).asReversed()
  calls.firstOrNull { it["url"] == url }?.let { return it }
  val changed = calls.isNotEmpty() && !apiOrigin(ctx, url, linkOf(ctx, fetchdef)) &&
    (live.isNotEmpty() || "" != originOf(url))
  return if (changed) calls[0] else null
}

private fun methodOf(fetchdef: Map<String, Any?>): String {
  val method = fetchdef["method"]
  return (if (method is String && "" != method) method else "GET").uppercase()
}

// As the JDK transport reads headers, where ts reads them as fetch does: a
// map, each name in lower case and the last of its spellings winning, a null
// value left unsent, any other as the text that goes out. A container that is
// not a map cannot be read.
internal fun headerRecord(headers: Any?): LinkedHashMap<String, Any?>? {
  val out = linkedMapOf<String, Any?>()
  if (null == headers) {
    return out
  }
  if (headers !is Map<*, *>) {
    return null
  }
  for ((name, value) in headers) {
    val key = name.toString().lowercase()
    out.remove(key)
    if (null != value) {
      out[key] = headerText(key, value)
    }
  }
  return out
}

@Suppress("UNCHECKED_CAST")
fun bareRefusal(ctx: Context, url: String, fetchdef: Map<String, Any?>, built: Map<String, Any?>): SdkError? {
  val changed = when {
    url != built["url"] -> "URL"
    methodOf(fetchdef) != built["method"] -> "method"
    else -> null
  }
  if (null != changed) {
    return ctx.makeError("binary_link_refused",
      "a request to another origin had its $changed changed after it was built")
  }
  val was = built["headers"] as Map<String, Any?>
  val now = headerRecord(fetchdef["headers"])
    ?: return ctx.makeError("binary_link_refused",
      "a request to another origin carries headers that cannot be read")
  val names = (was.keys + now.keys).filter { was[it] != now[it] }.toSortedSet()
  return if (names.isEmpty()) null else ctx.makeError("binary_link_refused",
    "a request to another origin had its headers changed after it was built: " +
      names.joinToString(", "))
}

// A bare request as sent, with its own headers, else refused; any other
// request as it is. The JDK client keeps no cookie or credential of its
// own, so there is nothing further to leave out.
@Suppress("UNCHECKED_CAST")
fun bareChecked(ctx: Context, url: String, fetchdef: MutableMap<String, Any?>): MutableMap<String, Any?> {
  val bare = bareOf(ctx, url, fetchdef) ?: return fetchdef
  bareRefusal(ctx, url, fetchdef, bare)?.let { throw it }
  val checked = LinkedHashMap(fetchdef)
  checked["headers"] = LinkedHashMap(bare["headers"] as Map<String, Any?>)
  checked["bare"] = bare
  return checked
}

// The check in front of the transport the client installed: its own, the
// test feature's mock or a caller's fetcher.
fun bareGuard(inner: FetcherFn): FetcherFn = { ctx, url, fetchdef -> inner(ctx, url, bareChecked(ctx, url, fetchdef)) }
