package SCALAPACKAGE.utility

import java.io.{BufferedInputStream, ByteArrayInputStream, FilterInputStream, IOException, InputStream,
  InputStreamReader, UncheckedIOException}
import java.net.{InetSocketAddress, ProxySelector, URI}
import java.net.http.{HttpClient, HttpRequest, HttpResponse}
import java.nio.charset.{Charset, StandardCharsets}
import java.security.{GeneralSecurityException, KeyStore, MessageDigest}
import java.security.cert.{CertificateException, CertificateFactory, X509Certificate}
import javax.net.ssl.{SSLContext, TrustManager, TrustManagerFactory, X509TrustManager}
import java.util.zip.{GZIPInputStream, Inflater, InflaterInputStream}
import java.util.{LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicReference
import java.util.function.{BiFunction, Function => JFunction}
import java.util.regex.Pattern
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

object Fetcher {

  // Clients keyed by proxy and TLS trust. Each HttpClient owns a connection
  // pool and a selector thread, so one per request reused nothing; one per
  // key pools across calls. None follows a redirect: followRedirects does.
  private val clients = new ConcurrentHashMap[String, HttpClient]()

  // What is under way, cancelled once the caller's signal is done.
  def awaitUntil[T](pending: java.util.concurrent.CompletableFuture[T],
      signal: java.util.concurrent.Future[_]): T = {
    while (true) {
      if (signal != null && signal.isDone) {
        pending.cancel(true)
        throw new java.util.concurrent.CancellationException("request aborted")
      }
      try return pending.get(10, java.util.concurrent.TimeUnit.MILLISECONDS)
      catch {
        case _: java.util.concurrent.TimeoutException =>
        case e: InterruptedException =>
          // As by a limit of a file transfer, which ends the request as well.
          pending.cancel(true)
          throw e
        case e: java.util.concurrent.ExecutionException => throw (if (e.getCause != null) e.getCause else e)
      }
    }
    null.asInstanceOf[T]
  }

  private def clientFor(fetchdef: JMap[String, Object], trust: (String, String)): HttpClient = {
    val proxy = fetchdef.get("proxy") match { case p: String => p; case _ => "" }
    val (pin, ca) = if (trust == null) ("", "") else trust

    clients.computeIfAbsent(proxy + "\n" + pin + "\n" + ca,
      new JFunction[String, HttpClient] {
        def apply(key: String): HttpClient = {
          val clientb = HttpClient.newBuilder().followRedirects(HttpClient.Redirect.NEVER)
          if (proxy != "") {
            try {
              val proxyUri = URI.create(proxy)
              val port = if (proxyUri.getPort < 0) 80 else proxyUri.getPort
              clientb.proxy(ProxySelector.of(new InetSocketAddress(proxyUri.getHost, port)))
            } catch { case _: RuntimeException => }
          }
          if (trust != null) clientb.sslContext(tlsContext(pin, ca))
          clientb.build()
        }
      })
  }

  // The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
  // the authority. Empty is unset; null for neither.
  def tlsTrust(ctx: Context): (String, String) = {
    if (ctx == null || ctx.client == null) return null
    def text(id: String): String = OptionUtility.option(ctx, OptionUtility.OPTION.get(id)) match {
      case v: String => v.trim
      case _ => ""
    }
    val fingerprint = text("tls.fingerprint")
    val ca = text("tls.ca")
    if (fingerprint.isEmpty && ca.isEmpty) return null
    val pin = fingerprint.toLowerCase(java.util.Locale.ROOT).stripPrefix("sha256:").replace(":", "")
    if (fingerprint.nonEmpty && !pin.matches("[0-9a-f]{64}")) {
      throw ctx.makeError("fetch_tls",
        OptionUtility.path("tls.fingerprint") + " is not a SHA-256 fingerprint of 64 hex digits")
    }
    (if (fingerprint.isEmpty) "" else pin, ca)
  }

  private def untrusted(cause: Exception): SdkError = {
    val refused = new SdkError("fetch_tls", "fetch: tls: " + cause.getMessage, null)
    refused.initCause(cause)
    refused
  }

  // Verification is replaced, never dropped: under a pin the certificate
  // presented must be the pinned one, which stands in for the trust store and
  // is still checked for its dates, and the JDK client checks its name as for
  // any certificate. A ca is the only authority.
  def tlsContext(pin: String, ca: String): SSLContext = {
    try {
      var authority: X509TrustManager = null
      if (ca.nonEmpty) {
        val store = KeyStore.getInstance(KeyStore.getDefaultType)
        store.load(null, null)
        val certs = CertificateFactory.getInstance("X.509")
          .generateCertificates(new ByteArrayInputStream(ca.getBytes(StandardCharsets.US_ASCII))).iterator()
        var count = 0
        while (certs.hasNext) {
          store.setCertificateEntry("ca" + count, certs.next())
          count += 1
        }
        val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm)
        tmf.init(store)
        authority = tmf.getTrustManagers()(0).asInstanceOf[X509TrustManager]
      }
      val chained = authority
      val trust: X509TrustManager = if (pin.isEmpty) chained else new X509TrustManager {
        def checkClientTrusted(chain: Array[X509Certificate], auth: String): Unit =
          throw new CertificateException("no client certificate is trusted")

        def checkServerTrusted(chain: Array[X509Certificate], auth: String): Unit = {
          if (chain == null || chain.isEmpty) throw new CertificateException("the server presented no certificate")
          if (chained != null) chained.checkServerTrusted(chain, auth)
          val seen = MessageDigest.getInstance("SHA-256").digest(chain(0).getEncoded).map(b => "%02x".format(b)).mkString
          if (pin != seen) throw new CertificateException(
            "the server's certificate is not the one " + OptionUtility.path("tls.fingerprint") + " names")
          chain(0).checkValidity()
        }

        def getAcceptedIssuers(): Array[X509Certificate] = Array.empty[X509Certificate]
      }
      val context = SSLContext.getInstance("TLS")
      context.init(null, Array[TrustManager](trust), null)
      context
    } catch {
      case e: GeneralSecurityException => throw untrusted(e)
      case e: IOException => throw untrusted(e)
    }
  }

  val GETONLY_ENV = "VOXGIG_GETONLY_GUARD"

  // A GET-only live run refuses any other method before it is sent. The error
  // names the path alone: the query can carry a credential.
  def getOnlyRefusal(fullurl: String, method: String): SdkError = {
    val upper = method.toUpperCase(java.util.Locale.ROOT)
    if ("TRUE" != System.getenv(GETONLY_ENV) || "GET" == upper) return null
    val scheme = fullurl.indexOf("://")
    val rest = if (scheme < 0) fullurl else fullurl.substring(scheme + 3).replaceFirst("^[^/?#]*", "")
    val path = rest.split("[?#]", 2)(0)
    new SdkError("fetch_getonly_block",
      "[GET-ONLY GUARD] blocked " + upper + " " + (if (path.isEmpty) "/" else path), null)
  }

  private val REDIRECT_STATUS = Set(301, 302, 303, 307, 308)
  private val REDIRECT_MAX = 5
  private val CREDENTIAL_HEADERS = Set("authorization", "cookie", "proxy-authorization")

  // What another origin is not sent: the names every client drops, and
  // whatever the SDK holds as a secret, by its name or by its value. Where
  // no registry is at hand to ask, the clean module answers.
  private def isCredential(ctx: Context, name: String, value: Object): Boolean = {
    if (CREDENTIAL_HEADERS.contains(name.toLowerCase(java.util.Locale.ROOT))) return true
    if (ctx != null && ctx.utility != null && ctx.utility.cleanSecret != null)
      ctx.utility.cleanSecret(ctx, name, value)
    else Clean.cleanSecret(ctx, name, value)
  }

  private val FILE_REDIRECT = Set(301, 302, 307, 308)

  // A request whose body was built from a binary source.
  private def carriesFile(ctx: Context): Boolean =
    ctx != null && ctx.sources != null && !ctx.sources.isEmpty

  // A transfer, or a request that carries a file.
  private def governed(ctx: Context, fetchdef: JMap[String, Object]): Boolean =
    Transfer.transferOf(ctx, fetchdef) != null || carriesFile(ctx)

  // Whether a request's body is a file, its operation's or one written by a link.
  private def sendsFile(ctx: Context, fetchdef: JMap[String, Object]): Boolean = carriesFile(ctx) ||
    (fetchdef.get("body") != null && "write" == Struct.getprop(Transfer.transferOf(ctx, fetchdef), "direction", null))

  private def sameOrigin(a: String, b: String): Boolean =
    try Transfer.origin(URI.create(a)) == Transfer.origin(URI.create(b))
    catch { case _: RuntimeException => false }

  // Left to follow, the JDK client sends another origin every header it does
  // not know for a credential, and a 307's body with them. Followed here
  // instead, around the SDK's own transport or a supplied one, which is asked
  // to follow nothing: each hop passes the GET-only guard; past REDIRECT_MAX
  // hops, or where a body would go to another origin, the 3xx is the answer,
  // except to a request that carries a file, which never resolves on one.
  // `first` is where the chain began.
  @scala.annotation.tailrec
  private[utility] def followRedirects(ctx: Context, fullurl: String, fetchdef: JMap[String, Object],
      hops: Int = 0, supplied: (String, JMap[String, Object]) => Object = null,
      left: Boolean = false, first: String = null, clock: Transfer.TransferClock = null): Object = {
    val began = if (first == null) fullurl else first
    val answer: Object =
      if (supplied == null) {
        val trust = tlsTrust(ctx)
        fetchOnce(ctx, fullurl, fetchdef,
          if (trust != null && Origin.trustHolds(ctx, fullurl, began, fetchdef)) trust else null, clock)
      }
      else {
        val asked = new LinkedHashMap[String, Object](fetchdef)
        asked.put("redirect", "manual")
        supplied(fullurl, asked)
      }
    val res = answer match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case other => return other
    }
    val location = res.get("headers") match {
      case h: JMap[_, _] => Response.headerValue(h, "location") match { case "" => null; case l => l }
      case _ => null
    }
    val status = res.get("status") match { case n: java.lang.Number => n.intValue; case _ => 0 }

    // A fetch that followed a redirect itself took the hop out of the rule.
    if (governed(ctx, fetchdef) && (java.lang.Boolean.TRUE == res.get("redirected") ||
        (res.get("url") match { case u: String if u.nonEmpty => !sameOrigin(u, fullurl); case _ => false }))) {
      closeBody(res)
      throw Transfer.redirectRefused(ctx, status, "the transport followed a redirect itself")
    }

    val filed = Transfer.transferOf(ctx, fetchdef) == null && carriesFile(ctx) && FILE_REDIRECT.contains(status)
    def unfollowed(why: String): Nothing = {
      closeBody(res)
      throw Transfer.redirectRefused(ctx, status, why)
    }

    // "manual" (set by the station feature's middleware under a hosts
    // policy) is answered by the 3xx, like any other response.
    if ("manual" == fetchdef.get("redirect")) return res
    if (location == null || !REDIRECT_STATUS.contains(status) || REDIRECT_MAX <= hops) {
      if (filed) unfollowed(if (location == null) "it names no location" else "it is past the redirect limit")
      return res
    }

    var from: URI = null
    var next: URI = null
    try {
      from = URI.create(fullurl)
      next = resolveLocation(from, location)
    }
    catch {
      case _: RuntimeException =>
        if (filed) unfollowed("its location is not a URL")
        return res
    }

    // As the JDK client rewrites it: a 303, and a 301 or 302 answering a
    // POST, become a GET without the body.
    val method = fetchdef.get("method") match {
      case s: String if s != "" => s.toUpperCase(java.util.Locale.ROOT)
      case _ => "GET"
    }
    val toget = 303 == status || ("POST" == method && 307 != status && 308 != status)
    val cross = Transfer.origin(next) != Transfer.origin(from)
    val link = Origin.linkOf(ctx, fetchdef)
    // A credential crosses origins only between two of the API's own.
    val leaves = cross && !(Origin.apiOrigin(ctx, fullurl, link) && Origin.apiOrigin(ctx, next.toString, link))
    var body = if (toget) null else fetchdef.get("body")

    if (toget && 303 != status && sendsFile(ctx, fetchdef)) {
      unfollowed("it would send the request again without its file")
    }

    // A file transfer, or a body that carries a file, decides each hop for
    // itself, here in the SDK's own loop.
    val transfer = Transfer.transferOf(ctx, fetchdef) match {
      case null if body != null && carriesFile(ctx) =>
        val w = new LinkedHashMap[String, Object]()
        w.put("direction", "write")
        w
      case t => t
    }
    if (transfer != null) {
      if (cross) Transfer.registerCapability(ctx, next)
      val resent = if (body == null) (null, false) else Transfer.resendBody(fetchdef)
      var why = Transfer.hopRefusal(ctx, transfer, fetchdef, from, next)
      if (why == null && resent._2) why = "its body, a stream, cannot be sent again"
      if (why != null) unfollowed(why)
      body = resent._1
    }
    else {
      // As the JDK client follows: to the same scheme, or up to https.
      val scheme = next.getScheme
      if (!(scheme.equalsIgnoreCase(from.getScheme) || "https".equalsIgnoreCase(scheme))) return res

      // A stream is read once, so it cannot be sent again either.
      if (body != null && (cross || body.isInstanceOf[java.io.InputStream])) return res
    }

    val headers = new LinkedHashMap[String, Object]()
    fetchdef.get("headers") match {
      case hm: JMap[_, _] =>
        val it = hm.asInstanceOf[JMap[String, Object]].entrySet().iterator()
        while (it.hasNext) {
          val h = it.next()
          val dropped =
            (toget && h.getKey.toLowerCase(java.util.Locale.ROOT).startsWith("content-")) ||
              (leaves && isCredential(ctx, h.getKey, h.getValue))
          if (!dropped) headers.put(h.getKey, h.getValue)
        }
      case _ =>
    }

    val nextdef = new LinkedHashMap[String, Object](fetchdef)
    nextdef.put("method", if (toget) "GET" else method)
    nextdef.put("headers", headers)
    if (body == null) nextdef.remove("body") else nextdef.put("body", body)

    closeBody(res)

    // A signature covers one request, so a hop is signed afresh while the
    // chain stays on the API's origins; once it has left them, no hop is
    // signed, and a bare request never is. A hop the GET-only guard refuses
    // is refused unsigned, as it is sent.
    val gone = left || leaves
    val signer = if (ctx == null || ctx.client == null || Origin.isBare(fetchdef)) null else ctx.client.signer
    val signed =
      if (gone || signer == null || getOnlyRefusal(next.toString, String.valueOf(nextdef.get("method"))) != null)
        nextdef
      else signer(ctx, next.toString, nextdef)

    followRedirects(ctx, next.toString, signed, hops + 1, supplied, gone, began, clock)
  }

  // An answer the SDK does not hand on lets its body go, as the transport
  // gave it or as a Response: a reader held as both its stream and its body
  // is closed once.
  def closeBody(res: Object): Unit = res match {
    case m: JMap[_, _] => closeBoth(m.get("stream"), m.get("body"))
    case r: Response => closeBoth(r.stream, r.body)
    case _ =>
  }

  private def closeBoth(stream: Object, body: Object): Unit = {
    close(stream)
    if (!(body eq stream)) close(body)
  }

  private def close(body: Any): Unit = body match {
    case in: java.io.InputStream => try in.close() catch { case _: Exception => }
    case _ =>
  }

  // A reference's scheme, authority, path, query and fragment.
  private val Reference = Pattern.compile("(?:([a-z][a-z0-9+.-]*):)?(?:[/\\\\]{2}([^/\\\\?#]*))?([^?#]*)" +
    "(?:\\?([^#]*))?(?:#(.*))?", Pattern.CASE_INSENSITIVE | Pattern.DOTALL)

  // What java.net.URI refuses in a path, and in a query or a fragment.
  private val InPath = "\"<>`{}|^[]"
  private val InQuery = "\"<>'`{}|^\\#"

  // A URL, or a reference from another one, as a browser reads its text.
  // java.net.URI refuses a blank or a quote there, and as it resolves one, two
  // slashes become one and a query alone takes the end of the path away.
  def resolveLocation(from: URI, location: String): URI = {
    val ref = Reference.matcher(location.trim.replaceAll("[\\t\\n\\r]", ""))
    ref.matches()
    val named = if (ref.group(1) != null || from == null) ref.group(1) else from.getScheme
    if (named == null) throw new IllegalArgumentException("no scheme")
    val scheme = named.toLowerCase(java.util.Locale.ROOT)
    var authority = ref.group(2)
    var path = escaped("", ref.group(3).replace('\\', '/'), InPath)
    var query = escaped("?", ref.group(4), InQuery)
    if (ref.group(1) == null && authority == null && from != null) {
      val base = if (from.getRawPath == null) "" else from.getRawPath
      authority = from.getRawAuthority
      if (path.isEmpty && query.isEmpty) query = escaped("?", from.getRawQuery, "")
      if (path.isEmpty) path = base
      else if (!path.startsWith("/")) path = base.substring(0, base.lastIndexOf('/') + 1) + path
    }
    val end = query + escaped("#", ref.group(5), InQuery)
    if (authority == null || authority.isEmpty) {
      if (scheme.startsWith("http")) throw new IllegalArgumentException("no host")
      return URI.create(scheme + ":" + (if (authority == null) "" else "//") + path + end)
    }
    val host = authority.lastIndexOf('@') + 1
    val own = if ("https" == scheme) ":(0*443)?$" else ":(0*80)?$"
    val made = URI.create(scheme + "://" + authority.substring(0, host) +
      authority.substring(host).toLowerCase(java.util.Locale.ROOT).replaceFirst(own, "") + dotless(path) + end)
    if (65535 < made.getPort) throw new IllegalArgumentException("no such port")
    made
  }

  // The text after its sign, "" for none, with each byte escaped that java.net.URI refuses.
  private def escaped(sign: String, text: String, refused: String): String = {
    if (text == null) return ""
    val bytes = text.getBytes(StandardCharsets.UTF_8)
    def hex(at: Int): Boolean = at < bytes.length && 0 <= Character.digit(bytes(at).toInt, 16)
    val out = new java.lang.StringBuilder(sign)
    for (i <- bytes.indices) {
      val char = bytes(i).toChar
      val kept = ' ' < bytes(i) && 0x7f != bytes(i) && refused.indexOf(char) < 0 &&
        ('%' != char || (hex(i + 1) && hex(i + 2)))
      if (kept) out.append(char) else out.append("%%%02X".format(bytes(i) & 0xff))
    }
    out.toString
  }

  private def dotless(path: String): String = {
    val kept = new java.util.ArrayList[String]()
    val parts = path.stripPrefix("/").split("/", -1)
    for (i <- parts.indices) {
      val dots = parts(i).replaceAll("(?i)%2e", ".")
      if (".." == dots && !kept.isEmpty) kept.remove(kept.size - 1)
      if (".." != dots && "." != dots) kept.add(parts(i)) else if (i == parts.length - 1) kept.add("")
    }
    "/" + String.join("/", kept)
  }

  // For a caller with no operation context, as the secrets exchange is: a
  // redirect follows the same rules, a credential told by the clean defaults.
  def defaultHttpFetch(fullurl: String, fetchdef: JMap[String, Object]): JMap[String, Object] =
    followRedirects(null, fullurl, fetchdef).asInstanceOf[JMap[String, Object]]

  // A file transfer's body goes in pieces, as its clock has to see.
  private def held(body: Array[Byte], clock: Transfer.TransferClock): HttpRequest.BodyPublisher = {
    val ticking = if (clock == null) null else clock.ticking
    if (ticking == null || body.isEmpty) HttpRequest.BodyPublishers.ofByteArray(body)
    else HttpRequest.BodyPublishers.fromPublisher(
      HttpRequest.BodyPublishers.ofInputStream(() => ticking(new ByteArrayInputStream(body))), body.length.toLong)
  }

  private def fetchOnce(ctx: Context, fullurl: String, fetchdef: JMap[String, Object],
      trust: (String, String), clock: Transfer.TransferClock): JMap[String, Object] = {
    var method = fetchdef.get("method") match { case s: String => s; case _ => "" }
    if ("" == method) method = "GET"
    val refused = getOnlyRefusal(fullurl, method)
    if (refused != null) throw refused

    // Every attempt and every hop: a file can have grown since the last one.
    Transfer.checkEmpty(ctx, fetchdef)
    var bodyPublisher = HttpRequest.BodyPublishers.noBody()
    fetchdef.get("body") match {
      case b: String if b != "" => bodyPublisher = held(b.getBytes(StandardCharsets.UTF_8), clock)
      case b: Array[Byte] => bodyPublisher = held(b, clock)
      case b: java.io.InputStream =>
        // Sent as it is read; sized when the plan declares its length, else
        // chunked, and a length of 0 is noBody's alone.
        // Given once: a client that sends a request again by itself would go on
        // from where the first try stopped.
        val once = new java.util.concurrent.atomic.AtomicReference[java.io.InputStream](b)
        val stream = HttpRequest.BodyPublishers.ofInputStream(() => once.getAndSet(null))
        val length = headerLong(fetchdef.get("headers"), "content-length")
        bodyPublisher =
          if (0 == length) HttpRequest.BodyPublishers.noBody()
          else if (0 < length) HttpRequest.BodyPublishers.fromPublisher(stream, length)
          else stream
      case null | _: String =>
      case b => throw new SdkError("request_body_encode", Plain.formless(b), null)
    }

    val reqb =
      try {
        val made = HttpRequest.newBuilder(URI.create(fullurl))
        // A publisher of nothing states a length of 0, which a GET has no use for.
        if ("GET" == method && 0 == bodyPublisher.contentLength()) made.GET()
        else made.method(method, bodyPublisher)
      }
      catch { case e: RuntimeException => throw new RuntimeException("fetch: invalid url: " + fullurl, e) }
    // A bound in milliseconds, for a caller beneath the timeout feature.
    fetchdef.get("timeout") match {
      case n: java.lang.Number if 0 < n.longValue() => reqb.timeout(java.time.Duration.ofMillis(n.longValue()))
      case _ =>
    }

    var hasUA = false
    fetchdef.get("headers") match {
      case hm: JMap[_, _] =>
        val it = hm.asInstanceOf[JMap[String, Object]].entrySet().iterator()
        while (it.hasNext) {
          val e = it.next()
          e.getValue match {
            // The JDK client sets the length itself, from the body publisher.
            case _ if "content-length".equalsIgnoreCase(e.getKey) =>
            case null =>
            case v =>
              if ("user-agent".equalsIgnoreCase(e.getKey)) hasUA = true
              reqb.setHeader(e.getKey, Plain.headerText(e.getKey, v))
          }
        }
      case _ =>
    }
    // The default User-Agent, unless the request is bare, is recorded with the
    // headers the request sent.
    if (!hasUA && !Origin.isBare(fetchdef)) {
      val agent = "PROJECTUSERAGENT"
      reqb.setHeader("User-Agent", agent)
      fetchdef.get("headers") match {
        case hm: JMap[_, _] => hm.asInstanceOf[JMap[String, Object]].put("user-agent", agent)
        case _ =>
      }
    }

    // A raw success body is left unread for the raw codec, which reads it to
    // maxBuffer and closes it, and so is each answer at a link, whose operation
    // answers JSON; any other body is read as text, as ever.
    val leg = java.lang.Boolean.TRUE == Struct.getprop(Transfer.transferOf(ctx, fetchdef), "leg", null)
    val raw = leg || (ctx != null && "raw" == Struct.getprop(Struct.getprop(ctx.point, "response"), "kind"))

    def send[T](handler: HttpResponse.BodyHandler[T]): HttpResponse[T] = fetchdef.get("signal") match {
      case signal: java.util.concurrent.Future[_] =>
        awaitUntil(clientFor(fetchdef, trust).sendAsync(reqb.build(), handler), signal)
      case _ => clientFor(fetchdef, trust).send(reqb.build(), handler)
    }

    // Closed once the answer is whole: the client fails one whose body closes before.
    val opened = new AtomicReference[InputStream]()
    val resp: HttpResponse[_ <: Object] =
      try {
        if (raw) send(HttpResponse.BodyHandlers.ofInputStream())
        else send(decodedText(ctx, opened))
      }
      catch { case e: Exception => throw new RuntimeException("fetch: " + e.getMessage, e) }
      finally ResultBody.cancel(opened.get())

    val headers = new LinkedHashMap[String, Object]()
    val hit = resp.headers().map().entrySet().iterator()
    while (hit.hasNext) {
      val h = hit.next()
      val vals = h.getValue
      if (vals.size() == 1) headers.put(h.getKey.toLowerCase(java.util.Locale.ROOT), vals.get(0))
      else headers.put(h.getKey.toLowerCase(java.util.Locale.ROOT), String.join(", ", vals))
    }

    val encoding = resp.headers().firstValue("content-encoding").orElse("").trim.toLowerCase(java.util.Locale.ROOT)
    val bodyText = resp.body() match {
      case null => ""
      case in: java.io.InputStream if leg || (200 <= resp.statusCode() && resp.statusCode() < 300) =>
        val out = new LinkedHashMap[String, Object]()
        out.put("status", java.lang.Integer.valueOf(resp.statusCode()))
        out.put("statusText", statusText(resp.statusCode()))
        out.put("headers", headers)
        out.put("body", decodedLate(in, encoding))
        out.put("url", fullurl)
        return out
      case in: java.io.InputStream if raw && java.lang.Boolean.TRUE ==
          Struct.getprop(Struct.getprop(ctx.point, "response"), "binary") =>
        // An error answer to a file point is read to a bound; the rest is let go.
        new String(ResultBody.head(decodedLate(in, encoding), ResultBody.ErrorBodyMax),
          charsetOf(resp.headers().firstValue("content-type").orElse("")))
      case in: java.io.InputStream =>
        try textOf(in.readAllBytes(), encoding, charsetOf(resp.headers().firstValue("content-type").orElse("")))
        catch { case e: Exception => throw new RuntimeException("fetch: " + e.getMessage, e) }
        finally in.close()
      case text: String => text
      case other => String.valueOf(other)
    }
    var unreadable = false
    val jsonText = Media.jsonText(bodyText)
    val jsonBody: Object =
      if (jsonText.isBlank) null
      else try Json.parse(jsonText)
      catch { case _: RuntimeException => unreadable = true; null }

    val out = new LinkedHashMap[String, Object]()
    out.put("status", java.lang.Integer.valueOf(resp.statusCode()))
    out.put("statusText", statusText(resp.statusCode()))
    out.put("headers", headers)
    out.put("json", new Media.TextJson(bodyText, jsonBody))
    out.put("body", bodyText)
    out.put("unreadable", java.lang.Boolean.valueOf(unreadable))
    // Where the answer came from, which the cost feature checks before it reads a price.
    out.put("url", fullurl)
    out
  }

  // The body as text, as BodyHandlers.ofString reads it, once a gzip or
  // deflate Content-Encoding is undone: HttpClient decodes none, and a server
  // may compress its answer whatever the request asked for.
  private def decodedText(ctx: Context, opened: AtomicReference[InputStream]): HttpResponse.BodyHandler[String] =
    (info: HttpResponse.ResponseInfo) => {
      val encoding = info.headers().firstValue("content-encoding").orElse("").trim.toLowerCase(java.util.Locale.ROOT)
      val ctype = info.headers().firstValue("content-type").orElse("")
      val charset = charsetOf(ctype)
      val reading = if (ctx == null || ctx.point == null) null
        else ResultBody.answerReader(ctx, info.statusCode(), java.util.Map.of("content-type", ctype,
          "content-length", info.headers().firstValue("content-length").orElse("")))
      if (reading != null && "events" == reading.reader) {
        HttpResponse.BodySubscribers.mapping[InputStream, String](
          HttpResponse.BodySubscribers.ofInputStream(),
          (in: InputStream) => { opened.set(in); eventText(in, encoding, charset, reading.takes) })
      }
      else HttpResponse.BodySubscribers.mapping[Array[Byte], String](
        HttpResponse.BodySubscribers.ofByteArray(),
        (bytes: Array[Byte]) => textOf(bytes, encoding, charset))
    }

  private def textOf(bytes: Array[Byte], encoding: String, charset: Charset): String =
    try new String(decodeBody(bytes, encoding), charset)
    catch {
      case e: IOException =>
        throw new UncheckedIOException("response body is not valid " + encoding + " data: " + e.getMessage, e)
    }

  // An event stream need not end: this stops just past the bound, and the
  // result step refuses the text by what is over. A reader waits for more
  // where its stream has more available, as an inflater always says it has.
  private def eventText(in: InputStream, encoding: String, charset: Charset, takes: Long): String = {
    val out = new java.lang.StringBuilder()
    val chunk = new Array[Char](8192)
    try {
      val reader = new InputStreamReader(new FilterInputStream(decodedStream(in, encoding)) {
        override def available(): Int = 0
      }, charset)
      var n = 0
      while (0 <= n && out.length() < takes) {
        n = reader.read(chunk)
        if (0 < n) out.append(chunk, 0, n)
      }
    }
    catch { case e: IOException => throw new UncheckedIOException(e.getMessage, e) }
    out.toString
  }

  private def headerLong(headers: Object, name: String): Long = headers match {
    case hm: JMap[_, _] =>
      val it = hm.asInstanceOf[JMap[String, Object]].entrySet().iterator()
      while (it.hasNext) {
        val e = it.next()
        if (name.equalsIgnoreCase(e.getKey)) {
          return try String.valueOf(e.getValue).trim.toLong catch { case _: NumberFormatException => -1L }
        }
      }
      -1L
    case _ => -1L
  }

  // A body read as it arrives, a gzip or deflate Content-Encoding undone, so
  // a bound counts the body the caller gets. An empty one is empty. Deflate is
  // zlib-wrapped, or raw as some servers send it.
  private def decodedStream(in: InputStream, encoding: String): InputStream = {
    val gzip = "gzip" == encoding || "x-gzip" == encoding
    if (!gzip && "deflate" != encoding) return in
    val buffered = new BufferedInputStream(in)
    buffered.mark(2)
    val head = buffered.readNBytes(2)
    buffered.reset()
    if (head.isEmpty) buffered
    else if (gzip) new GZIPInputStream(buffered)
    else {
      val zlib = head.length > 1 && (head(0) & 0x0f) == 8 &&
        (((head(0) & 0xff) << 8) | (head(1) & 0xff)) % 31 == 0
      new InflaterInputStream(buffered, new Inflater(!zlib))
    }
  }

  // As decodedStream, from the first read on: an answer keeps its status where
  // its body is not what its header says.
  private def decodedLate(in: InputStream, encoding: String): InputStream = new InputStream {
    private lazy val decoded = decodedStream(in, encoding)
    override def read(): Int = {
      val one = new Array[Byte](1)
      if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
    }
    override def read(buf: Array[Byte], off: Int, len: Int): Int = decoded.read(buf, off, len)
    override def close(): Unit = in.close()
  }

  def decodeBody(bytes: Array[Byte], encoding: String): Array[Byte] = {
    val in = decodedStream(new ByteArrayInputStream(if (bytes == null) Array.emptyByteArray else bytes), encoding)
    try in.readAllBytes() finally in.close()
  }

  def charsetOf(contentType: String): Charset = {
    for (part <- contentType.split(";")) {
      val kv = part.trim.split("=", 2)
      if (kv.length == 2 && "charset".equalsIgnoreCase(kv(0).trim)) {
        return try Charset.forName(kv(1).trim.replace("\"", ""))
        catch { case _: RuntimeException => StandardCharsets.UTF_8 }
      }
    }
    StandardCharsets.UTF_8
  }

  def statusText(status: Int): String = status match {
    case 200 => "OK"
    case 201 => "Created"
    case 202 => "Accepted"
    case 204 => "No Content"
    case 301 => "Moved Permanently"
    case 302 => "Found"
    case 304 => "Not Modified"
    case 400 => "Bad Request"
    case 401 => "Unauthorized"
    case 403 => "Forbidden"
    case 404 => "Not Found"
    case 405 => "Method Not Allowed"
    case 408 => "Request Timeout"
    case 409 => "Conflict"
    case 422 => "Unprocessable Entity"
    case 425 => "Too Early"
    case 429 => "Too Many Requests"
    case 500 => "Internal Server Error"
    case 502 => "Bad Gateway"
    case 503 => "Service Unavailable"
    case 504 => "Gateway Timeout"
    case _ => ""
  }

  def fetcher(ctx: Context, fullurl: String, sent: JMap[String, Object]): Object = {
    val fetchdef = Origin.bareChecked(ctx, fullurl, sent)

    if ("live" != ctx.client.mode) {
      throw ctx.makeError("fetch_mode_block",
        "Request blocked by mode: \"" + ctx.client.mode + "\" (URL was: \"" + fullurl + "\")")
    }

    if (java.lang.Boolean.TRUE == OptionUtility.featureOption(ctx, "test", "active")) {
      throw ctx.makeError("fetch_test_block",
        "Request blocked as test feature is active (URL was: \"" + fullurl + "\")")
    }

    var sysFetch = OptionUtility.option(ctx, OptionUtility.OPTION.get("system.fetch"))
    if (sysFetch eq Struct.UNDEF) sysFetch = null

    val transfer = Transfer.transferOf(ctx, fetchdef)
    if (sysFetch == null && transfer == null) return followRedirects(ctx, fullurl, fetchdef)

    val clock = if (sysFetch == null) new Transfer.TransferClock() else null

    // A transfer, or a request carrying a file, is held to the hop rule
    // whatever fetch sends it.
    val send: (Context, JMap[String, Object]) => Object = sysFetch match {
      case null => (own, d) => followRedirects(own, fullurl, d, clock = clock)
      case bf: BiFunction[_, _, _] =>
        // Scala checks no exception, and the steps after this one take a runtime one alone.
        val supplied: (String, JMap[String, Object]) => Object = (u, d) =>
          try {
            Transfer.checkEmpty(ctx, d)
            bf.asInstanceOf[BiFunction[String, JMap[String, Object], Object]].apply(u, d)
          }
          catch {
            case err: RuntimeException => throw err
            case err: Exception => throw new RuntimeException(err.getMessage, err)
          }
        (own, d) => if (governed(own, d)) followRedirects(own, fullurl, d, 0, supplied) else supplied(fullurl, d)
      case _ =>
        throw ctx.makeError("fetch_invalid", OptionUtility.path("system.fetch") + " is not a valid function")
    }
    if (transfer == null) send(ctx, fetchdef) else Transfer.timed(ctx, fetchdef, send, clock)
  }

  // The one way to send a request to another origin: bare, with the headers
  // given and nothing of the client's. A credential among them is the link's
  // own, sent as stated and masked for its call.
  def bareRequest(ctx: Context, url: String, spec: JMap[String, Object]): Object = {
    val asked = if (spec == null) new LinkedHashMap[String, Object]() else spec
    val headers = new LinkedHashMap[String, Object]()
    asked.get("headers") match {
      case hm: JMap[_, _] =>
        hm.forEach((name, raw) => {
          val value = if (raw == null) "null" else Plain.headerText(String.valueOf(name), raw.asInstanceOf[Object])
          headers.put(String.valueOf(name).toLowerCase(java.util.Locale.ROOT), value)
          if (isCredential(ctx, String.valueOf(name), value)) stated(ctx, value)
        })
      case _ =>
    }
    val fetchdef = new LinkedHashMap[String, Object]()
    fetchdef.put("method", (asked.get("method") match {
      case m: String if m.nonEmpty => m
      case _ => "GET"
    }).toUpperCase(java.util.Locale.ROOT))
    fetchdef.put("headers", headers)
    for (key <- List("body", "signal", "transfer", "reopen") if asked.get(key) != null) {
      fetchdef.put(key, asked.get(key))
    }
    val record = Origin.markBare(url, fetchdef).get("bare").asInstanceOf[JMap[String, Object]]
    Origin.bareSent(ctx, record, false)
    try ctx.utility.fetcher(ctx, url, fetchdef)
    finally Origin.bareSent(ctx, record, true)
  }

  private val SCHEME_TOKEN = "^[A-Za-z][\\w.+-]*\\s+(\\S+)$".r

  // The whole value, and the token after a scheme word.
  private def stated(ctx: Context, value: String): Unit = {
    if (ctx.utility == null || ctx.utility.cleanAddCall == null) return
    ctx.utility.cleanAddCall(ctx, value)
    value.trim match {
      case SCHEME_TOKEN(token) => ctx.utility.cleanAddCall(ctx, token)
      case _ =>
    }
  }
}
