package KOTLINPACKAGE.utility

import java.io.ByteArrayInputStream
import java.io.FilterInputStream
import java.io.IOException
import java.io.InputStream
import java.io.UncheckedIOException
import java.net.InetSocketAddress
import java.net.ProxySelector
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.nio.charset.Charset
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicReference
import java.util.function.BiFunction
import java.util.zip.GZIPInputStream
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.struct.Struct

// Clients keyed by proxy and TLS trust. Each HttpClient owns a connection
// pool and a selector thread, so one per request reused nothing; one per key
// pools across calls. None follows a redirect: followRedirects does.
private val clients = ConcurrentHashMap<String, HttpClient>()

// What is under way, cancelled once the caller's signal is done.
internal fun <T> awaitUntil(pending: java.util.concurrent.CompletableFuture<T>,
  signal: java.util.concurrent.Future<*>?): T {
  while (true) {
    if (true == signal?.isDone) {
      pending.cancel(true)
      throw java.util.concurrent.CancellationException("request aborted")
    }
    try {
      return pending.get(10, java.util.concurrent.TimeUnit.MILLISECONDS)
    } catch (e: java.util.concurrent.TimeoutException) {
      // Still in flight: look at the signal again.
    } catch (e: InterruptedException) {
      // As by a limit of a file transfer, which ends the request as well.
      pending.cancel(true)
      throw e
    } catch (e: java.util.concurrent.ExecutionException) {
      throw e.cause ?: e
    }
  }
}

private fun clientFor(fetchdef: MutableMap<String, Any?>, trust: Pair<String, String>?): HttpClient {
  val praw = fetchdef["proxy"]
  val proxy = if (praw is String) praw else ""
  val pin = trust?.first ?: ""
  val ca = trust?.second ?: ""

  return clients.computeIfAbsent(proxy + "\n" + pin + "\n" + ca) {
    val clientb = HttpClient.newBuilder().followRedirects(HttpClient.Redirect.NEVER)
    if ("" != proxy) {
      try {
        val proxyUri = URI.create(proxy)
        val port = if (proxyUri.port < 0) 80 else proxyUri.port
        clientb.proxy(ProxySelector.of(InetSocketAddress(proxyUri.host, port)))
      } catch (e: RuntimeException) {
        // Unparseable proxy target: direct connection, as the go transport.
      }
    }
    if (null != trust) {
      clientb.sslContext(tlsContext(pin, ca))
    }
    clientb.build()
  }
}

// The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
// the authority. Empty is unset; null for neither.
internal fun tlsTrust(ctx: Context?): Pair<String, String>? {
  if (null == ctx) {
    return null
  }
  val fingerprint = (Option.option(ctx, Option.OPTION["tls.fingerprint"]) as? String)?.trim() ?: ""
  val ca = (Option.option(ctx, Option.OPTION["tls.ca"]) as? String)?.trim() ?: ""
  if (fingerprint.isEmpty() && ca.isEmpty()) {
    return null
  }
  val pin = fingerprint.lowercase().removePrefix("sha256:").replace(":", "")
  if (fingerprint.isNotEmpty() && !Regex("[0-9a-f]{64}").matches(pin)) {
    throw ctx.makeError("fetch_tls",
      Option.path("tls.fingerprint") + " is not a SHA-256 fingerprint of 64 hex digits")
  }
  return Pair(if (fingerprint.isEmpty()) "" else pin, ca)
}

private fun untrusted(cause: Exception): SdkError {
  val refused = SdkError("fetch_tls", "fetch: tls: " + cause.message, null)
  refused.initCause(cause)
  return refused
}

// Verification is replaced, never dropped: under a pin the certificate
// presented must be the pinned one, which stands in for the trust store and
// is still checked for its dates, and the JDK client checks its name as for
// any certificate. A ca is the only authority.
internal fun tlsContext(pin: String, ca: String): SSLContext {
  try {
    var authority: X509TrustManager? = null
    if (ca.isNotEmpty()) {
      val store = KeyStore.getInstance(KeyStore.getDefaultType())
      store.load(null, null)
      CertificateFactory.getInstance("X.509")
        .generateCertificates(ByteArrayInputStream(ca.toByteArray(Charsets.US_ASCII)))
        .forEachIndexed { i, cert -> store.setCertificateEntry("ca" + i, cert) }
      val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
      tmf.init(store)
      authority = tmf.trustManagers[0] as X509TrustManager
    }
    val chained = authority
    val trust: X509TrustManager = if (pin.isEmpty()) chained!! else object : X509TrustManager {
      override fun checkClientTrusted(chain: Array<X509Certificate>?, auth: String?) {
        throw CertificateException("no client certificate is trusted")
      }

      override fun checkServerTrusted(chain: Array<X509Certificate>?, auth: String?) {
        if (null == chain || chain.isEmpty()) {
          throw CertificateException("the server presented no certificate")
        }
        chained?.checkServerTrusted(chain, auth)
        val seen = MessageDigest.getInstance("SHA-256").digest(chain[0].encoded)
          .joinToString("") { "%02x".format(it) }
        if (pin != seen) {
          throw CertificateException("the server's certificate is not the one " +
            Option.path("tls.fingerprint") + " names")
        }
        chain[0].checkValidity()
      }

      override fun getAcceptedIssuers(): Array<X509Certificate> = arrayOf()
    }
    val context = SSLContext.getInstance("TLS")
    context.init(null, arrayOf<TrustManager>(trust), null)
    return context
  } catch (e: GeneralSecurityException) {
    throw untrusted(e)
  } catch (e: IOException) {
    throw untrusted(e)
  }
}

internal const val GETONLY_ENV = "VOXGIG_GETONLY_GUARD"

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
internal fun getOnlyRefusal(fullurl: String, method: String): SdkError? {
  val upper = method.uppercase()
  if ("TRUE" != System.getenv(GETONLY_ENV) || "GET" == upper) {
    return null
  }
  var rest = fullurl
  val scheme = rest.indexOf("://")
  if (scheme >= 0) {
    rest = rest.substring(scheme + 3).replaceFirst(Regex("^[^/?#]*"), "")
  }
  val path = rest.split(Regex("[?#]"), 2)[0].ifEmpty { "/" }
  return SdkError("fetch_getonly_block", "[GET-ONLY GUARD] blocked $upper $path", null)
}

private val REDIRECT_STATUS = listOf(301, 302, 303, 307, 308)
private const val REDIRECT_MAX = 5
private val CREDENTIAL_HEADERS = listOf("authorization", "cookie", "proxy-authorization")

// What another origin is not sent: the names every client drops, and
// whatever the SDK holds as a secret, by its name or by its value. Where
// no registry is at hand to ask, the clean module answers.
private fun isCredential(ctx: Context?, name: String, value: Any?): Boolean {
  if (CREDENTIAL_HEADERS.contains(name.lowercase())) {
    return true
  }
  val utility = ctx?.utility
  return if (ctx != null && utility != null) utility.cleanSecret(ctx, name, value)
  else cleanSecret(ctx, name, value)
}

// Left to follow, the JDK client sends another origin every header it does
// not know for a credential, and a 307's body with them. Followed here
// instead: each hop passes the GET-only guard; past REDIRECT_MAX hops, or
// where a body would go to another origin, the 3xx is the answer.
internal fun followRedirects(
  ctx: Context?, fullurl: String, fetchdef: MutableMap<String, Any?>, clock: Transfer.TransferClock? = null,
): MutableMap<String, Any?> {
  val trust = tlsTrust(ctx)
  @Suppress("UNCHECKED_CAST")
  return followRedirects(ctx, fullurl, fetchdef) { url, def ->
    fetchOnce(ctx, url, def, trust?.takeIf { trustHolds(ctx, url, fullurl, def) }, clock)
  } as MutableMap<String, Any?>
}

private val FILE_REDIRECT = listOf(301, 302, 307, 308)

// Whether a request's body is a file, its operation's or one written by a link.
private fun sendsFile(ctx: Context?, fetchdef: Map<String, Any?>): Boolean = Transfer.carriesFile(ctx) ||
  (fetchdef["body"] != null && "write" == Transfer.transferOf(ctx, fetchdef)?.get("direction"))

// The hop loop around any fetch. A file transfer, or a request that
// carries a file, is held to the hop rule; a supplied fetch is asked not to
// follow, and an answer it followed itself is refused.
internal fun followRedirects(
  ctx: Context?, fullurl: String, fetchdef: MutableMap<String, Any?>,
  once: (String, MutableMap<String, Any?>) -> Any?,
): Any? {
  // "manual" (set by the station feature's middleware under a hosts
  // policy) is answered by the 3xx, like any other response.
  val manual = "manual" == fetchdef["redirect"]
  var url = fullurl
  var def = fetchdef
  var left = false
  val link = linkOf(ctx, fetchdef)

  var hops = 0
  while (true) {
    val governed = Transfer.governed(ctx, def)
    val asked = if (governed && !manual) LinkedHashMap(def).also { it["redirect"] = "manual" } else def
    val res = once(url, asked)
    val status = statusOf(Struct.getprop(res, "status", null))

    // A fetch that followed a redirect itself took the hop out of the rule.
    val landed = Struct.getprop(res, "url", null)
    if (governed && (true == Struct.getprop(res, "redirected", null) ||
        (landed is String && landed.isNotEmpty() && !sameOrigin(landed, url)))) {
      release(res)
      throw Transfer.redirectRefused(ctx, status, "the transport followed a redirect itself")
    }
    if (manual) {
      return res
    }

    // A request that carries a file never resolves on a redirect it leaves.
    val filed = Transfer.transferOf(ctx, def) == null && Transfer.carriesFile(ctx) &&
      FILE_REDIRECT.contains(status)
    val location = Struct.getprop(Struct.getprop(res, "headers", null), "location", null)
    if (location !is String || !REDIRECT_STATUS.contains(status) || REDIRECT_MAX <= hops) {
      if (!filed) {
        return res
      }
      release(res)
      throw Transfer.redirectRefused(ctx, status, if (location !is String) "it names no location"
      else "it is past the redirect limit")
    }

    val from: URI
    val next: URI
    try {
      from = URI.create(url)
      next = resolveLocation(from, location)
    } catch (e: RuntimeException) {
      if (!filed) {
        return res
      }
      release(res)
      throw Transfer.redirectRefused(ctx, status, "its location is not a URL")
    }

    var transfer = Transfer.transferOf(ctx, def)
    if (transfer == null && !Transfer.carriesFile(ctx)) {
      // As the JDK client follows: to the same scheme, or up to https.
      val scheme = next.scheme
      if (!(scheme.equals(from.scheme, ignoreCase = true) || "https".equals(scheme, ignoreCase = true))) {
        return res
      }
    }

    // As the JDK client rewrites it: a 303, and a 301 or 302 answering a
    // POST, become a GET without the body.
    val given = def["method"]
    val method = if (given is String && "" != given) given.uppercase() else "GET"
    val toget = 303 == status || ("POST" == method && 307 != status && 308 != status)
    val cross = Transfer.origin(next) != Transfer.origin(from)
    // A credential crosses origins only between two of the API's own.
    val leaves = cross && !(apiOrigin(ctx, url, link) && apiOrigin(ctx, next.toString(), link))
    var body = if (toget) null else def["body"]

    if (toget && 303 != status && sendsFile(ctx, def)) {
      release(res)
      throw Transfer.redirectRefused(ctx, status, "it would send the request again without its file")
    }

    // A file transfer, or a body that carries a file, decides each hop for itself.
    if (transfer == null && body != null && Transfer.carriesFile(ctx)) {
      transfer = mutableMapOf<String, Any?>("direction" to "write")
    }
    if (transfer != null) {
      if (cross) {
        Transfer.registerCapability(ctx, next)
      }
      val resent = if (body == null) arrayOf<Any?>(null) else Transfer.resendBody(def)
      var why = Transfer.hopRefusal(ctx, transfer, def, from, next)
      if (why == null && resent == null) {
        why = "its body, a stream, cannot be sent again"
      }
      if (why != null) {
        release(res)
        throw Transfer.redirectRefused(ctx, status, why)
      }
      body = resent!![0]
    }
    // A stream is read once, so it cannot be sent again either.
    else if (body != null && (cross || body is InputStream)) {
      return res
    }

    val headers = linkedMapOf<String, Any?>()
    val sent = def["headers"]
    if (sent is Map<*, *>) {
      for ((k, v) in sent) {
        val name = k.toString()
        val dropped = (toget && name.lowercase().startsWith("content-")) ||
          (leaves && isCredential(ctx, name, v))
        if (!dropped) {
          headers[name] = v
        }
      }
    }

    val nextdef = LinkedHashMap(def)
    nextdef["method"] = if (toget) "GET" else method
    nextdef["headers"] = headers
    if (body == null) {
      nextdef.remove("body")
    } else {
      nextdef["body"] = body
    }

    release(res)

    // A signature covers one request, so a hop is signed afresh while the
    // chain stays on the API's origins; once it has left them, no hop is
    // signed, and a bare request never is. A hop the GET-only guard refuses
    // is refused unsigned, as it is sent.
    left = left || leaves
    val signer = if (isBare(def)) null else ctx?.client?.signer
    val signed = if (ctx == null || left || signer == null ||
      getOnlyRefusal(next.toString(), nextdef["method"].toString()) != null) nextdef
      else signer(ctx, next.toString(), nextdef)

    url = next.toString()
    def = signed
    hops++
  }
}

internal fun statusOf(status: Any?): Int = (status as? Number)?.toInt() ?: -1

private fun sameOrigin(a: String, b: String): Boolean = try {
  Transfer.origin(URI.create(a)) == Transfer.origin(URI.create(b))
} catch (e: RuntimeException) {
  false
}

// An answer the SDK does not hand on lets its body go, as the transport gave
// it or as a Response: a reader held as both its stream and its body is
// closed once.
fun release(res: Any?) {
  val stream = if (res is Response) res.stream else Struct.getprop(res, "stream", null)
  val body = if (res is Response) res.body else Struct.getprop(res, "body", null)
  close(stream)
  if (body !== stream) {
    close(body)
  }
}

private fun close(body: Any?) {
  if (body is java.io.Closeable) {
    try {
      body.close()
    } catch (e: IOException) {
      // Nothing more is read from it either way.
    }
  }
}

// A reference's scheme, authority, path, query and fragment.
private val REFERENCE = Regex("(?:([a-z][a-z0-9+.-]*):)?(?:[/\\\\]{2}([^/\\\\?#]*))?([^?#]*)" +
  "(?:\\?([^#]*))?(?:#(.*))?", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))

// What java.net.URI refuses in a path, and in a query or a fragment.
private const val IN_PATH = "\"<>`{}|^[]"
private const val IN_QUERY = "\"<>'`{}|^\\#"

/**
 * A URL, or a reference from another one, as a browser reads its text.
 * java.net.URI refuses a blank or a quote there, and as it resolves one, two
 * slashes become one and a query alone takes the end of the path away.
 */
fun resolveLocation(from: URI?, location: String): URI {
  val ref = REFERENCE.matchEntire(location.trim { it <= ' ' }.replace(Regex("[\\t\\n\\r]"), ""))!!.groups
  val scheme = (ref[1]?.value ?: from?.scheme)?.lowercase() ?: throw IllegalArgumentException("no scheme")
  var authority = ref[2]?.value
  var path = escaped("", ref[3]?.value?.replace('\\', '/'), IN_PATH)
  var query = escaped("?", ref[4]?.value, IN_QUERY)
  if (ref[1] == null && authority == null && from != null) {
    val base = from.rawPath.orEmpty()
    authority = from.rawAuthority
    if ("" == path && "" == query) query = escaped("?", from.rawQuery, "")
    path = when {
      path.startsWith("/") -> path
      "" == path -> base
      else -> base.substring(0, base.lastIndexOf('/') + 1) + path
    }
  }
  val end = query + escaped("#", ref[5]?.value, IN_QUERY)
  if (authority.isNullOrEmpty()) {
    if (scheme.startsWith("http")) throw IllegalArgumentException("no host")
    return URI.create(scheme + ":" + (if (authority == null) "" else "//") + path + end)
  }
  val host = authority.lastIndexOf('@') + 1
  val own = Regex(if ("https" == scheme) ":(0*443)?$" else ":(0*80)?$")
  val made = URI.create(scheme + "://" + authority.substring(0, host) +
    authority.substring(host).lowercase().replaceFirst(own, "") + dotless(path) + end)
  if (65535 < made.port) throw IllegalArgumentException("no such port")
  return made
}

// The text after its sign, "" for none, with each byte escaped that java.net.URI refuses.
private fun escaped(sign: String, text: String?, refused: String): String {
  if (text == null) return ""
  val out = StringBuilder(sign)
  val bytes = text.toByteArray()
  val hex = { at: Int -> at < bytes.size && 0 <= Character.digit(bytes[at].toInt(), 16) }
  for ((i, byte) in bytes.withIndex()) {
    val char = byte.toInt().toChar()
    val kept = ' '.code < byte && 0x7f != byte.toInt() && char !in refused &&
      ('%' != char || (hex(i + 1) && hex(i + 2)))
    if (kept) out.append(char) else out.append("%%%02X".format(byte.toInt() and 0xff))
  }
  return out.toString()
}

private fun dotless(path: String): String {
  val kept = mutableListOf<String>()
  val parts = path.removePrefix("/").split("/")
  for ((i, part) in parts.withIndex()) {
    val dots = part.replace("%2e", ".", ignoreCase = true)
    if (".." == dots) kept.removeLastOrNull()
    if (".." != dots && "." != dots) kept.add(part) else if (i == parts.size - 1) kept.add("")
  }
  return "/" + kept.joinToString("/")
}

// For a caller with no operation context, as the secrets exchange is: a
// redirect follows the same rules, a credential told by the clean defaults.
fun defaultHttpFetch(fullurl: String, fetchdef: MutableMap<String, Any?>): MutableMap<String, Any?> =
  followRedirects(null, fullurl, fetchdef)

// A file transfer's body goes in pieces, as its clock has to see.
private fun held(body: ByteArray, clock: Transfer.TransferClock?): HttpRequest.BodyPublisher {
  val ticking = clock?.ticking
  return if (ticking == null || body.isEmpty()) HttpRequest.BodyPublishers.ofByteArray(body)
    else HttpRequest.BodyPublishers.fromPublisher(
      HttpRequest.BodyPublishers.ofInputStream { ticking(ByteArrayInputStream(body)) }, body.size.toLong())
}

// A file's answer is left unread, as a stream, whatever its status, and so is
// each answer at a link, whose operation answers JSON; a raw text's success is
// as well, for the bounded reader. Every other body is read whole as text, as
// before.
@Suppress("UNCHECKED_CAST")
private fun fetchOnce(
  ctx: Context?, fullurl: String, fetchdef: MutableMap<String, Any?>, trust: Pair<String, String>?,
  clock: Transfer.TransferClock?,
): MutableMap<String, Any?> {
  val leg = true == Transfer.transferOf(ctx, fetchdef)?.get("leg")
  val answer = Struct.getprop(ctx?.point, "response", null)
  val raw = leg || "raw" == Struct.getprop(answer, "kind", null)
  var method = if (fetchdef["method"] is String) fetchdef["method"] as String else ""
  if ("" == method) {
    method = "GET"
  }
  getOnlyRefusal(fullurl, method)?.let { throw it }

  // Every attempt and every hop: a file can have grown since the last one.
  Transfer.checkEmpty(ctx, fetchdef)
  val body = fetchdef["body"]
  if (body != null && body !is String && body !is ByteArray && body !is InputStream) {
    throw SdkError("request_body_encode", formless(body, ""), null)
  }
  var bodyPublisher: HttpRequest.BodyPublisher = HttpRequest.BodyPublishers.noBody()
  if (body is String && "" != body) {
    bodyPublisher = held(body.toByteArray(), clock)
  } else if (body is ByteArray) {
    bodyPublisher = held(body, clock)
  } else if (body is InputStream) {
    // Given once: a client that sends a request again by itself would go on
    // from where the first try stopped.
    val stream = AtomicReference(body)
    bodyPublisher = HttpRequest.BodyPublishers.ofInputStream { stream.getAndSet(null) }
    // The client sets the length itself: a declared one makes the body
    // fixed-length rather than chunked, and a length of 0 is noBody's alone.
    val declared = (fetchdef["headers"] as? Map<*, *>)?.get("content-length") as? String
    if (declared != null && Regex("\\d{1,18}").matches(declared)) {
      val length = declared.toLong()
      bodyPublisher = if (0L == length) HttpRequest.BodyPublishers.noBody()
        else HttpRequest.BodyPublishers.fromPublisher(bodyPublisher, length)
    }
  }

  val reqb: HttpRequest.Builder
  try {
    reqb = HttpRequest.newBuilder(URI.create(fullurl))
    // A publisher of nothing states a length of 0, which a GET has no use for.
    if ("GET" == method && 0L == bodyPublisher.contentLength()) reqb.GET() else reqb.method(method, bodyPublisher)
  } catch (e: RuntimeException) {
    throw RuntimeException("fetch: invalid url: $fullurl", e)
  }
  // A bound in milliseconds, for a caller beneath the timeout feature.
  (fetchdef["timeout"] as? Number)?.toLong()?.takeIf { it > 0 }?.let {
    reqb.timeout(java.time.Duration.ofMillis(it))
  }

  var hasUA = false
  val headersRaw = fetchdef["headers"]
  if (headersRaw is MutableMap<*, *>) {
    for (h in (headersRaw as MutableMap<String, Any?>).entries) {
      val hv = h.value
      if (hv != null && !"content-length".equals(h.key, ignoreCase = true)) {
        if ("user-agent".equals(h.key, ignoreCase = true)) {
          hasUA = true
        }
        reqb.setHeader(h.key, headerText(h.key, hv))
      }
    }
  }
  // Default User-Agent — some CDNs block Java's default, unless the request is
  // bare. It is recorded with the headers the request sent.
  if (!hasUA && !isBare(fetchdef)) {
    val agent = "PROJECTUSERAGENT"
    reqb.setHeader("User-Agent", agent)
    if (headersRaw is MutableMap<*, *>) {
      (headersRaw as MutableMap<String, Any?>)["user-agent"] = agent
    }
  }

  val resp: HttpResponse<*>
  // Closed once the answer is whole: the client fails one whose body closes before.
  val opened = AtomicReference<InputStream?>()
  try {
    val req = reqb.build()
    val client = clientFor(fetchdef, trust)
    val signal = fetchdef["signal"]
    fun <T> sendWith(handler: HttpResponse.BodyHandler<T>): HttpResponse<T> =
      if (signal is java.util.concurrent.Future<*>) awaitUntil(client.sendAsync(req, handler), signal)
      else client.send(req, handler)
    resp = if (raw) sendWith(HttpResponse.BodyHandlers.ofInputStream())
      else sendWith(decodedText(ctx, opened))
  } catch (e: Exception) {
    throw RuntimeException("fetch: " + e.message, e)
  } finally {
    ResultBody.cancel(opened.get())
  }

  val headers = linkedMapOf<String, Any?>()
  for ((k, vals) in resp.headers().map()) {
    if (vals.size == 1) {
      headers[k.lowercase()] = vals[0]
    } else {
      headers[k.lowercase()] = vals.joinToString(", ")
    }
  }

  val bodyText: String
  if (raw) {
    val stream = decodedLate(resp.body() as InputStream,
      (headers["content-encoding"] as? String ?: "").trim().lowercase())
    if (leg || resp.statusCode() < 300 || true == Struct.getprop(answer, "binary", null)) {
      val out = linkedMapOf<String, Any?>()
      out["status"] = resp.statusCode()
      out["statusText"] = statusText(resp.statusCode())
      out["headers"] = headers
      out["body"] = stream
      out["url"] = fullurl
      return out
    }
    // The refusal of a raw text is read to a bound; the rest is let go.
    bodyText = String(ResultBody.head(stream, ERROR_BODY_MAX),
      charsetOf(headers["content-type"] as? String ?: ""))
  } else {
    bodyText = resp.body() as String? ?: ""
  }
  var jsonBody: Any? = null
  var unreadable = false
  val jsonText = Media.jsonText(bodyText)
  if (jsonText.isNotBlank()) {
    try {
      jsonBody = Json.parse(jsonText)
    } catch (e: RuntimeException) {
      unreadable = true
    }
  }
  val out = linkedMapOf<String, Any?>()
  out["status"] = resp.statusCode()
  out["statusText"] = statusText(resp.statusCode())
  out["headers"] = headers
  out["json"] = Media.TextJson(bodyText, jsonBody)
  out["body"] = bodyText
  out["unreadable"] = unreadable
  // Where the answer came from, which the cost feature checks before it reads a price.
  out["url"] = fullurl
  return out
}

// The body as text, as BodyHandlers.ofString reads it, once a gzip or deflate
// Content-Encoding is undone: HttpClient decodes none, and a server may
// compress its answer whatever the request asked for.
internal fun decodedText(ctx: Context?, opened: AtomicReference<InputStream?>):
  HttpResponse.BodyHandler<String> = HttpResponse.BodyHandler { info ->
    val encoding = info.headers().firstValue("content-encoding").orElse("").trim().lowercase()
    val type = info.headers().firstValue("content-type").orElse("")
    val charset = charsetOf(type)
    val reading = if (ctx?.point == null) null else ResultBody.answerReader(ctx, info.statusCode(),
      mapOf("content-type" to type,
        "content-length" to info.headers().firstValue("content-length").orElse("")))
    if (reading != null && "events" == reading.reader) {
      HttpResponse.BodySubscribers.mapping(HttpResponse.BodySubscribers.ofInputStream()) { input ->
        opened.set(input)
        eventText(input, encoding, charset, reading.takes)
      }
    } else {
      HttpResponse.BodySubscribers.mapping(HttpResponse.BodySubscribers.ofByteArray()) { bytes ->
        try {
          String(decodeBody(bytes, encoding), charset)
        } catch (e: IOException) {
          throw UncheckedIOException("response body is not valid $encoding data: ${e.message}", e)
        }
      }
    }
  }

// An event stream need not end: this stops just past the bound, and the
// result step refuses the text by what is over. A reader waits for more
// where its stream has more available, as an inflater always says it has.
private fun eventText(input: InputStream, encoding: String, charset: Charset, takes: Long): String {
  val out = StringBuilder()
  val chunk = CharArray(8192)
  try {
    val reader = object : FilterInputStream(decodedStream(input, encoding)) {
      override fun available(): Int = 0
    }.reader(charset)
    while (out.length < takes) {
      val n = reader.read(chunk)
      if (n < 0) break
      out.append(chunk, 0, n)
    }
  } catch (e: IOException) {
    throw UncheckedIOException(e.message, e)
  }
  return out.toString()
}

// A compressed stream is undone as it is read, so the bound counts the body
// the caller gets. An empty one is empty. Deflate is zlib-wrapped, or raw as
// some servers send it.
internal fun decodedStream(input: InputStream, encoding: String): InputStream {
  val gzip = "gzip" == encoding || "x-gzip" == encoding
  if (!gzip && "deflate" != encoding) return input
  val buffered = input.buffered()
  buffered.mark(2)
  val head = buffered.readNBytes(2)
  buffered.reset()
  if (head.isEmpty()) return buffered
  if (gzip) return GZIPInputStream(buffered)
  val zlib = head.size > 1 && (head[0].toInt() and 0x0f) == 8 &&
    (((head[0].toInt() and 0xff) shl 8) or (head[1].toInt() and 0xff)) % 31 == 0
  return InflaterInputStream(buffered, Inflater(!zlib))
}

// As decodedStream, from the first read on: an answer keeps its status where
// its body is not what its header says.
private fun decodedLate(input: InputStream, encoding: String): InputStream = object : InputStream() {
  private var decoded: InputStream? = null

  override fun read(): Int {
    val one = ByteArray(1)
    return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xff
  }

  override fun read(buf: ByteArray, off: Int, len: Int): Int =
    (this.decoded ?: decodedStream(input, encoding).also { this.decoded = it }).read(buf, off, len)

  override fun close() = input.close()
}

internal fun decodeBody(bytes: ByteArray?, encoding: String): ByteArray =
  decodedStream(ByteArrayInputStream(bytes ?: ByteArray(0)), encoding).use { it.readAllBytes() }

internal fun charsetOf(contentType: String): Charset {
  for (part in contentType.split(";")) {
    val kv = part.trim().split("=", limit = 2)
    if (kv.size == 2 && "charset".equals(kv[0].trim(), ignoreCase = true)) {
      return try {
        Charset.forName(kv[1].trim().replace("\"", ""))
      } catch (e: RuntimeException) {
        Charsets.UTF_8
      }
    }
  }
  return Charsets.UTF_8
}

// HTTP/2 responses carry no reason phrase; use the standard text for
// common codes so statusText stays informative.
fun statusText(status: Int): String {
  return when (status) {
    200 -> "OK"
    201 -> "Created"
    202 -> "Accepted"
    204 -> "No Content"
    301 -> "Moved Permanently"
    302 -> "Found"
    304 -> "Not Modified"
    400 -> "Bad Request"
    401 -> "Unauthorized"
    403 -> "Forbidden"
    404 -> "Not Found"
    405 -> "Method Not Allowed"
    408 -> "Request Timeout"
    409 -> "Conflict"
    422 -> "Unprocessable Entity"
    425 -> "Too Early"
    429 -> "Too Many Requests"
    500 -> "Internal Server Error"
    502 -> "Bad Gateway"
    503 -> "Service Unavailable"
    504 -> "Gateway Timeout"
    else -> ""
  }
}

@Suppress("UNCHECKED_CAST")
fun fetcher(ctx: Context, fullurl: String, fetchdef: MutableMap<String, Any?>): Any? {
  val sent = bareChecked(ctx, fullurl, fetchdef)

  if ("live" != ctx.client!!.mode) {
    throw ctx.makeError(
      "fetch_mode_block",
      "Request blocked by mode: \"" + ctx.client!!.mode +
        "\" (URL was: \"" + fullurl + "\")",
    )
  }

  if (true == Option.featureOption(ctx, "test", "active")) {
    throw ctx.makeError(
      "fetch_test_block",
      "Request blocked as test feature is active (URL was: \"" + fullurl + "\")",
    )
  }

  val sysFetch = Option.option(ctx, Option.OPTION["system.fetch"])

  if (sysFetch != null && sysFetch !is BiFunction<*, *, *>) {
    throw ctx.makeError("fetch_invalid", Option.path("system.fetch") + " is not a valid function")
  }
  val system = sysFetch as BiFunction<String, MutableMap<String, Any?>, Any?>?

  // A file transfer is held to its connect and idle limits, whatever sends it.
  if (Transfer.transferOf(ctx, sent) == null) {
    return send(ctx, system, fullurl, sent)
  }
  val clock = if (system == null) Transfer.TransferClock() else null
  val res = Transfer.timed(ctx, sent, clock) { def -> send(ctx, system, fullurl, def, clock) }
  if (res is RuntimeException) {
    throw res
  }
  return res
}

// A supplied fetch decides redirects for itself, unless the request is a
// file transfer or carries a file: then the hop rule holds around it.
private fun send(ctx: Context, system: BiFunction<String, MutableMap<String, Any?>, Any?>?,
  fullurl: String, fetchdef: MutableMap<String, Any?>, clock: Transfer.TransferClock? = null): Any? = when {
  system == null -> followRedirects(ctx, fullurl, fetchdef, clock)
  !Transfer.governed(ctx, fetchdef) -> ask(ctx, system, fullurl, fetchdef)
  else -> followRedirects(ctx, fullurl, fetchdef) { url, def -> ask(ctx, system, url, def) }
}

// Kotlin checks no exception, and the steps after this one take a runtime one alone.
private fun ask(ctx: Context, system: BiFunction<String, MutableMap<String, Any?>, Any?>, url: String,
  fetchdef: MutableMap<String, Any?>): Any? = try {
  Transfer.checkEmpty(ctx, fetchdef)
  system.apply(url, fetchdef)
} catch (err: Exception) {
  throw err as? RuntimeException ?: RuntimeException(err.message, err)
}

// The one way to send a request to another origin: bare, with the headers
// given and nothing of the client's. A credential among them is the link's
// own, sent as stated and masked for its call.
fun bareRequest(ctx: Context, url: String, spec: Map<String, Any?>?): Any? {
  val given = spec ?: mapOf()
  val headers = linkedMapOf<String, Any?>()
  (given["headers"] as? Map<*, *>)?.forEach { (name, raw) ->
    val value = raw?.let { headerText(name.toString(), it) } ?: "null"
    headers[name.toString().lowercase()] = value
    if (isCredential(ctx, name.toString(), value)) {
      stated(ctx, value)
    }
  }
  val method = given["method"]
  val fetchdef = linkedMapOf<String, Any?>(
    "method" to (if (method is String && "" != method) method else "GET").uppercase(),
    "headers" to headers,
  )
  for (key in listOf("body", "signal", "transfer", "reopen")) {
    given[key]?.let { fetchdef[key] = it }
  }
  @Suppress("UNCHECKED_CAST")
  val record = markBare(url, fetchdef)["bare"] as Map<String, Any?>
  bareSent(ctx, record, false)
  try {
    return ctx.utility!!.fetcher(ctx, url, fetchdef)
  } finally {
    bareSent(ctx, record, true)
  }
}

private val SCHEME_TOKEN = Regex("^[A-Za-z][\\w.+-]*\\s+(\\S+)$")

// The whole value, and the token after a scheme word.
private fun stated(ctx: Context, value: String) {
  val utility = ctx.utility ?: return
  utility.cleanAddCall(ctx, value)
  SCHEME_TOKEN.matchEntire(value.trim())?.let { utility.cleanAddCall(ctx, it.groupValues[1]) }
}
