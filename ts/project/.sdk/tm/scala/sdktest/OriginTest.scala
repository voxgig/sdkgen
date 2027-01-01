// The origin rule: the API's credentials go only to the API's origins, and a
// bare request to any other carries nothing of the client's. Through the
// client's own fetcher, against two listeners. No case names an entity of
// this SDK's model.

import java.io.ByteArrayInputStream
import java.lang.reflect.{InvocationTargetException, Method, Modifier}
import java.net.{InetSocketAddress, URLEncoder}
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, Collections, HashMap, LinkedHashMap, List => JList, Map => JMap, TreeMap}
import java.util.function.{BiFunction, Supplier}

import com.sun.net.httpserver.{HttpExchange, HttpServer}

import SCALAPACKAGE.core.{Config, Context, FetcherFn, Point, ProjectNameSDK, SdkEntity, SdkError, Spec}
import SCALAPACKAGE.utility.{CleanConfig, Fetcher, MakePoint, OptionUtility, Origin}
import SCALAPACKAGE.utility.struct.Struct

object SdkOriginTestMain {

  private val KEY = "APIKEY-canary-k4f8w2"
  private val BEARER = "BEARER-canary-b7d2x5"
  private val OPT = "OPTION-canary-o5h3j7"
  private val COOKIE = "COOKIE-canary-c2m8l6"
  private val STATED = "STATED-canary-l1k5m3"
  private val SECRET = "SECRET-canary-s9p4v1"
  private val CAPSIG = "CAPSIG-p9o8i7u6y5"
  private val CAPKEY = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
  private val CAPTOKEN = "captok-7"
  // As a store signs a download, plain values beside the secret ones.
  private val SIGNED = "/file?X-Amz-Algorithm=HMAC-SHA256&X-Amz-Credential=" +
    URLEncoder.encode(CAPKEY, StandardCharsets.UTF_8) +
    "&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=" + CAPTOKEN +
    "&X-Amz-Signature=" + CAPSIG + "&response-content-type=application%2Foctet-stream" +
    "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"
  // Under a name no scheme places its credential in.
  private val CRUMB = "origin-probe=" + COOKIE

  final case class Arrival(where: String, host: String, method: String, path: String,
    headers: JMap[String, String], body: String)

  final case class Op(accessor: Method, op: String)

  final class Skip(why: String) extends RuntimeException(why)

  private val arrivals = Collections.synchronizedList(new ArrayList[Arrival]())

  private var apibase = ""
  // One listener, reached by two names: a declared server, and another host.
  private var declared = ""
  private var otherhost = ""

  private def om(kv: (String, Object)*): JMap[String, Object] = SdkTestSupport.om(kv*)
  private def jl(xs: Object*): JList[Object] = SdkTestSupport.jl(xs*)
  private def off(): JMap[String, Object] = om("active" -> java.lang.Boolean.FALSE)

  private def check(cond: Boolean, msg: => String): Unit = if (!cond) throw new AssertionError(msg)

  private def same(exp: Any, act: Any, what: String = ""): Unit =
    check(exp == act, what + " expected <" + exp + ">, got <" + act + ">")

  private def listener(where: String): HttpServer = {
    val one = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0)
    one.createContext("/", (ex: HttpExchange) => {
      val body = new String(ex.getRequestBody.readAllBytes(), StandardCharsets.UTF_8)
      val headers = new TreeMap[String, String]()
      ex.getRequestHeaders.entrySet().forEach(h =>
        headers.put(h.getKey.toLowerCase(java.util.Locale.ROOT), String.join(", ", h.getValue)))
      val path = ex.getRequestURI.getPath
      arrivals.add(Arrival(where, headers.get("host"), ex.getRequestMethod, path, headers, body))
      // An operation's path is the SDK's own, so a call names its redirect in a header.
      val route = headers.getOrDefault("x-origin-route", "")
      val location =
        if ("api" == where) {
          if ("/up" == path || "declared" == route) declared + "/landed"
          else if ("/up-other" == path || "elsewhere" == route) otherhost + "/landed"
          else if ("/signed" == path) otherhost + SIGNED
          else null
        }
        else if ("/hop" == path) otherhost + "/landed"
        else if ("/hop-same" == path) "/landed"
        else null
      if (location != null) {
        ex.getResponseHeaders.set("location", location)
        ex.sendResponseHeaders(if ("api" == where) 307 else 302, -1)
      }
      else {
        val out = "{}".getBytes(StandardCharsets.UTF_8)
        val head = "HEAD" == ex.getRequestMethod
        ex.getResponseHeaders.set("content-type", "application/json")
        val created = "/created" == path
        if (created) ex.getResponseHeaders.set("location", otherhost + SIGNED)
        ex.sendResponseHeaders(if ("/denied" == path) 403 else if (created) 201 else 200,
          if (head) -1 else out.length.toLong)
        if (!head) {
          val os = ex.getResponseBody
          try os.write(out) finally os.close()
        }
      }
      ex.close()
    })
    one.start()
    one
  }

  private def at(where: String): List[Arrival] =
    arrivals.synchronized(arrivals.toArray(new Array[Arrival](0)).toList.filter(_.where == where))

  private def sdk(opts: JMap[String, Object]): ProjectNameSDK = {
    val keyed = SdkTestSupport.keyed(opts)
    new ProjectNameSDK(SdkTestSupport.atPath(if (keyed != null) keyed else SdkTestSupport.signed(opts)))
  }

  // Whether this SDK's credential is itself a header named Cookie, which the
  // API is then sent in place of the options'.
  private def replaced(): Boolean = {
    val keyed = SdkTestSupport.keyed(SdkTestSupport.credential(KEY, SECRET))
    val auth = if (keyed == null) null else Struct.getprop(SdkTestSupport.schemeOf(keyed), "auth", null)
    !List("query", "cookie").contains(Struct.getprop(auth, "in", null)) &&
      "cookie".equalsIgnoreCase(String.valueOf(Struct.getprop(auth, "name", null)))
  }

  // A live client of the API listener, its credential placed where this SDK
  // places one, beside a header and a cookie set as options.
  private def client(extra: JMap[String, Object] = null): ProjectNameSDK = {
    val opts = SdkTestSupport.credential(KEY, SECRET)
    opts.put("base", apibase)
    opts.put("headers", om("x-opt" -> OPT, "cookie" -> CRUMB))
    if (extra != null) opts.putAll(extra)
    sdk(opts)
  }

  private def ctxOf(client: ProjectNameSDK, point: JMap[String, Object]): Context = {
    val ctxmap = om("opname" -> "load")
    if (point != null) ctxmap.put("point", point)
    client.getUtility().makeContext(ctxmap, client.getRootCtx())
  }

  // What the client masks in every call.
  private def kept(client: ProjectNameSDK): List[String] =
    client.getRootCtx().cleancfg.asInstanceOf[CleanConfig].values

  private def status(res: Object): Int = Struct.getprop(res, "status", null) match {
    case n: Number => n.intValue
    case _ => -1
  }

  private def stated(): JMap[String, Object] =
    om("Content-Type" -> "application/octet-stream", "Range" -> "bytes=0-9")

  private def refused(run: => Object): SdkError =
    try {
      run
      throw new AssertionError("expected a refusal")
    }
    catch { case err: SdkError => err }

  // --- apiOrigin -------------------------------------------------------------

  def apiOriginTheBaseAServerThePointDeclaresAndALinksOriginAreTheApis(): Unit = {
    val client = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(om("base" -> "https://api.example.test/v1")))
    val none = ctxOf(client, null)
    for (url <- List("https://api.example.test/v2/x", "https://API.example.test",
        "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d")) {
      check(Origin.apiOrigin(none, url), url)
    }
    val point = om("servers" -> jl(om("url" -> "https://upload.example.test/api/2.0"),
      om("url" -> "https://{region}.example.test")))
    check(Origin.apiOrigin(ctxOf(client, point), "https://upload.example.test/v1/x"), "a server the point declares")
    check(Origin.apiOrigin(none, "https://files.example.test/a/b", om("origins" -> jl("https://files.example.test"))),
      "a link's origin")
  }

  def apiOriginAnotherPointsServerAnotherHostAndAnUnreadableUrlAreNot(): Unit = {
    val client = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(om("base" -> "https://api.example.test/v1")))
    val none = ctxOf(client, null)
    val urls: List[Object] = List("http://api.example.test/v1/x", "https://api.example.test:8443/v1/x",
      "https://upload.example.test/v1/x", "https://example.test/v1", "https://api.example.test.evil.test/v1",
      "https://user:pw@api.example.test.evil.test/", "//api.example.test/x", "/v1/x", "v1/x", "",
      "not a url", "file:///etc/passwd", Integer.valueOf(42), null)
    for (url <- urls) check(!Origin.apiOrigin(none, url), String.valueOf(url))

    val pointed = ctxOf(client, om("servers" -> jl(om("url" -> "https://upload.example.test/api/2.0"),
      om("url" -> "https://{region}.example.test"))))
    check(!Origin.apiOrigin(ctxOf(client, om("servers" -> jl())), "https://upload.example.test/v1/x"),
      "another point's server")
    check(!Origin.apiOrigin(pointed, "http://upload.example.test/v1/x"), "another scheme")
    check(!Origin.apiOrigin(pointed, "https://eu.example.test/x"), "a server still naming a variable")
    check(!Origin.apiOrigin(none, "https://files.example.test/a", om("origins" -> jl())),
      "a link that declares no origin")
    check(!Origin.apiOrigin(none, "https://files.example.test:444/a", om("origins" -> jl("https://files.example.test"))),
      "another port of a link's origin")

    val local = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(om("base" -> declared)))
    check(Origin.apiOrigin(ctxOf(local, null), declared + "/x"), "the base")
    check(!Origin.apiOrigin(ctxOf(local, null), otherhost + "/x"), "127.0.0.1 and localhost are two origins")
  }

  // --- the bare request -------------------------------------------------------

  def bareRequestAnotherOriginIsSentNothingOfTheClients(): Unit = {
    arrivals.clear()
    val c = client()
    val cx = ctxOf(c, null)

    // The control: the API is sent the options' header and cookie, and the
    // credential where this SDK places one.
    val prepared = c.prepare(om("path" -> "/ok"))
    val canaries = scala.collection.mutable.ListBuffer(KEY, OPT, COOKIE)
    prepared.get("headers").asInstanceOf[JMap[String, Object]].values().forEach(v => v match {
      case s: String if cx.utility.cleanSecret(cx, "x-probe", s) => canaries += s
      case _ =>
    })
    same(200, status(cx.utility.fetcher(cx, String.valueOf(prepared.get("url")), prepared)))
    val control = at("api").head
    same(OPT, control.headers.get("x-opt"))
    check(replaced() || String.valueOf(control.headers.get("cookie")).contains(CRUMB),
      "the API was not sent the cookie")
    for (canary <- canaries.drop(3)) check(control.headers.containsValue(canary), "the API was not sent " + canary)

    for (method <- List("GET", "HEAD", "PUT")) {
      val spec = om("method" -> method, "headers" -> stated())
      if ("PUT" == method) spec.put("body", "BYTES")
      same(403, status(Fetcher.bareRequest(cx, declared + "/denied", spec)), method)
    }
    val away = at("other")
    same(3, away.size)
    for (a <- away) {
      same("application/octet-stream", a.headers.get("content-type"), a.method)
      same("bytes=0-9", a.headers.get("range"), a.method)
      check("PROJECTUSERAGENT" != a.headers.get("user-agent"), a.method + ": the SDK's user agent was sent")
      for (name <- List("authorization", "cookie", "x-opt", "x-api-key")) {
        check(a.headers.get(name) == null, a.method + " " + name)
      }
      for (canary <- canaries) {
        check(!(a.headers.toString.contains(canary) || a.path.contains(canary)), a.method + " carries " + canary)
      }
    }
  }

  def bareRequestACredentialTheLinkStatesIsSentAsStatedAndMaskedFromThenOn(): Unit = {
    arrivals.clear()
    val cx = ctxOf(client(om("auth" -> off())), null)
    check(!cx.utility.cleanSecret(cx, "x-note", "Token " + STATED), "masked before it was stated")
    same(200, status(Fetcher.bareRequest(cx, declared + "/landed", om("method" -> "GET",
      "headers" -> om("authorization" -> ("Token " + STATED), "x-amz-meta-note" -> "kept")))))
    val a = at("other").head
    same("Token " + STATED, a.headers.get("authorization"))
    same("kept", a.headers.get("x-amz-meta-note"))
    check(cx.utility.cleanSecret(cx, "x-note", "Token " + STATED), "the stated credential is not masked")
    check(!String.valueOf(cx.utility.clean(cx, om("note" -> ("the token is " + STATED)))).contains(STATED),
      "the stated token is not masked")
  }

  def bareRequestACredentialTheLinkStatesEndsWithItsCall(): Unit = {
    val one = client(om("auth" -> off()))
    val before = kept(one)
    val cx = ctxOf(one, null)
    same(200, status(Fetcher.bareRequest(cx, declared + "/landed",
      om("method" -> "GET", "headers" -> om("authorization" -> ("Token " + STATED))))))
    check(cx.utility.cleanSecret(cx, "x-note", "Token " + STATED), "the call does not mask it")
    check(!cx.utility.cleanSecret(ctxOf(one, null), "x-note", "Token " + STATED), "a later call masks it")
    same(before, kept(one), "the client keeps it")
  }

  def bareRequestARedirectedOneKeepsItsCredentialOnItsOwnOrigin(): Unit = {
    arrivals.clear()
    val cx = ctxOf(client(om("auth" -> off())), null)
    for (path <- List("/hop-same", "/hop")) {
      same(200, status(Fetcher.bareRequest(cx, declared + path,
        om("method" -> "GET", "headers" -> om("authorization" -> ("Token " + STATED))))), path)
    }
    val seen = at("other").map { a =>
      check("PROJECTUSERAGENT" != a.headers.get("user-agent"), a.path + ": the SDK's user agent was sent")
      a.host + a.path + " " + a.headers.getOrDefault("authorization", "-")
    }
    val one = declared.substring(7)
    val two = otherhost.substring(7)
    same(List(one + "/hop-same Token " + STATED, one + "/landed Token " + STATED,
      one + "/hop Token " + STATED, two + "/landed -"), seen)
  }

  def bareRequestAStreamBodyReachesAnotherOriginWithItsBytes(): Unit = {
    arrivals.clear()
    val cx = ctxOf(client(om("auth" -> off())), null)
    same(200, status(Fetcher.bareRequest(cx, declared + "/landed", om("method" -> "PUT",
      "headers" -> om("content-type" -> "application/octet-stream"),
      "body" -> new ByteArrayInputStream("STREAMED-BYTES".getBytes(StandardCharsets.UTF_8))))))
    same(1, at("other").size)
    check("PROJECTUSERAGENT" != at("other").head.headers.get("user-agent"), "the SDK's user agent was sent")
    same("STREAMED-BYTES", at("other").head.body)
  }

  // A test-only wrapper beneath every feature, through options.utility: it
  // changes what reaches the base transport, which a recording system.fetch
  // stands in for the network beneath.
  private def wrapped(change: JMap[String, Object] => JMap[String, Object], sent: JList[String]): ProjectNameSDK = {
    val recorder: BiFunction[String, JMap[String, Object], Object] = (url: String, _: JMap[String, Object]) => {
      sent.add(url)
      answer()
    }
    val wrapper: FetcherFn = (cx, url, fetchdef) => Fetcher.fetcher(cx, url, change(fetchdef))
    val opts = SdkTestSupport.credential(KEY, SECRET)
    opts.putAll(om("base" -> apibase, "auth" -> off(), "system" -> om("fetch" -> recorder),
      "utility" -> om("fetcher" -> wrapper)))
    new ProjectNameSDK(SdkTestSupport.atPath(opts))
  }

  private def headed(fetchdef: JMap[String, Object], headers: Object): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object](fetchdef)
    out.put("headers", headers)
    out
  }

  private def plus(fetchdef: JMap[String, Object], name: String, value: Object): JMap[String, Object] = {
    val headers = new LinkedHashMap[String, Object](fetchdef.get("headers").asInstanceOf[JMap[String, Object]])
    headers.put(name, value)
    headed(fetchdef, headers)
  }

  def bareRequestAWrapperThatAddsChangesOrRespellsAHeaderFailsIt(): Unit = {
    val changes: List[(String, JMap[String, Object] => JMap[String, Object])] = List(
      ("x-added", d => plus(d, "x-added", "added-value")),
      ("x-added ", d => { d.get("headers").asInstanceOf[JMap[String, Object]].put("X-Added", "added-value"); d }),
      ("range", d => plus(d, "range", "bytes=0-99999")),
      ("range ", d => plus(d, "range", null)),
      ("authorization", d => plus(d, "Authorization", "Bearer " + BEARER)),
    )
    for ((label, change) <- changes) {
      val name = label.trim
      val sent = Collections.synchronizedList(new ArrayList[String]())
      val cx = ctxOf(wrapped(change, sent), null)
      for (method <- List("GET", "HEAD", "PUT")) {
        val headers = stated()
        headers.put("authorization", "Token " + STATED)
        val spec = om("method" -> method, "headers" -> headers)
        if ("PUT" == method) spec.put("body", "BYTES")
        val err = refused(Fetcher.bareRequest(cx, declared + "/landed", spec))
        same("binary_link_refused", err.code, label + method)
        check(err.getMessage.contains(name), err.getMessage)
        for (value <- List("added-value", "99999", BEARER, STATED)) check(!err.getMessage.contains(value), err.getMessage)
      }
      same(List(), sent.toArray.toList, label + ": a refused request was sent")
      cx.utility.fetcher(cx, apibase + "/ok", om("method" -> "GET", "headers" -> om("x-opt" -> OPT)))
      same(List(apibase + "/ok"), sent.toArray.toList, label + ": the API request")
    }
  }

  def bareRequestHeadersHandedOnInAnotherCarrierAreReadOrRefused(): Unit = {
    def withAuth(out: JMap[String, Object], name: String): JMap[String, Object] = {
      out.put(name, "Bearer " + BEARER)
      out
    }
    val carriers: List[(String, JMap[String, Object] => Object)] = List(
      ("a hash map", h => withAuth(new HashMap[String, Object](h), "authorization")),
      ("a map without case", h => {
        val out = new TreeMap[String, Object](String.CASE_INSENSITIVE_ORDER)
        out.putAll(h)
        withAuth(out, "Authorization")
      }),
      ("an immutable map", h => JMap.copyOf(withAuth(new LinkedHashMap[String, Object](h), "authorization"))),
      ("a scala map", _ => Map("authorization" -> ("Bearer " + BEARER))),
      ("a list of pairs", _ => jl(jl("authorization", "Bearer " + BEARER))),
      ("text", _ => "authorization: Bearer " + BEARER),
      ("a value that is not text", h => {
        val out = new LinkedHashMap[String, Object](h)
        out.put("authorization", jl("Bearer " + BEARER))
        out
      }),
    )
    for ((label, carrier) <- carriers) {
      val sent = Collections.synchronizedList(new ArrayList[String]())
      val client = wrapped(d => headed(d, carrier(d.get("headers").asInstanceOf[JMap[String, Object]])), sent)
      val err = refused(Fetcher.bareRequest(ctxOf(client, null), declared + "/landed",
        om("method" -> "GET", "headers" -> stated())))
      same("binary_link_refused", err.code, label)
      check(!err.getMessage.contains(BEARER), err.getMessage)
      check(err.getMessage.contains("authorization") || err.getMessage.contains("cannot be read"),
        label + ": " + err.getMessage)
      same(List(), sent.toArray.toList, label + ": a refused request was sent")
    }
  }

  // --- the redirect loop ------------------------------------------------------

  private def apiHeaders(): JMap[String, Object] = om("authorization" -> ("Bearer " + BEARER),
    "x-api-key" -> KEY, "cookie" -> CRUMB, "x-opt" -> OPT)

  def redirectAHopToTheServerThePointDeclaresKeepsTheCredential(): Unit = {
    arrivals.clear()
    val cx = ctxOf(client(om("auth" -> off())), om("servers" -> jl(om("url" -> (declared + "/api/2.0")))))
    same(200, status(cx.utility.fetcher(cx, apibase + "/up", om("method" -> "GET", "headers" -> apiHeaders()))))
    val landed = at("other")
    same(1, landed.size)
    same(declared.substring(7), landed.head.host)
    same("Bearer " + BEARER, landed.head.headers.get("authorization"))
    same(KEY, landed.head.headers.get("x-api-key"))
    same(CRUMB, landed.head.headers.get("cookie"))
    same(OPT, landed.head.headers.get("x-opt"))
  }

  def redirectTheSamePathAtAnotherHostOrFromAPointThatDeclaresNoServerCarriesNone(): Unit = {
    val point = om("servers" -> jl(om("url" -> (declared + "/api/2.0"))))
    for ((path, served) <- List(("/up-other", point), ("/up", om()), ("/up", null))) {
      arrivals.clear()
      val cx = ctxOf(client(om("auth" -> off())), served)
      same(200, status(cx.utility.fetcher(cx, apibase + path, om("method" -> "GET", "headers" -> apiHeaders()))))
      val landed = at("other")
      same(1, landed.size, path)
      for (name <- List("authorization", "x-api-key", "cookie")) {
        check(landed.head.headers.get(name) == null, path + ": " + name + " was sent")
      }
      same(OPT, landed.head.headers.get("x-opt"), path)
    }
  }

  def redirectWhatOneNamesIsMaskedForItsCallAndTheClientKeepsNone(): Unit = {
    arrivals.clear()
    val one = client()
    val before = kept(one)
    val seen = List("CAPSIG", CAPSIG, CAPKEY, CAPTOKEN, otherhost + SIGNED).mkString(" ")
    val plain = "host 3600 application/octet-stream attachment; filename=talk.wav"

    val download = ctxOf(one, null)
    same(200, status(download.utility.fetcher(download, apibase + "/signed", om("method" -> "GET",
      "headers" -> apiHeaders(), "transfer" -> om("slot" -> "file", "direction" -> "read")))))
    same(1, at("other").size)

    // An answer that names a resource there, as the create of an upload session does.
    val create = ctxOf(one, om())
    create.spec = new Spec(om("base" -> apibase, "path" -> "created", "method" -> "POST"))
    same(201, create.utility.makeRequest(create).status)

    for (call <- List(download, create)) {
      same("CAPSIG" + " [redacted]" * 4, call.utility.clean(call, seen))
      same(plain, call.utility.clean(call, plain))
    }
    val later = ctxOf(one, null)
    same(seen, later.utility.clean(later, seen), "a later call masks it")
    same(before, kept(one), "the client keeps it")
  }

  def redirectTheAnswerNamesTheUrlItCameFrom(): Unit = {
    val cx = ctxOf(client(om("auth" -> off())), om("servers" -> jl(om("url" -> (declared + "/api/2.0")))))
    val res = cx.utility.fetcher(cx, apibase + "/up", om("method" -> "GET", "headers" -> apiHeaders()))
    same(declared + "/landed", Struct.getprop(res, "url", null))
    val direct = cx.utility.fetcher(cx, apibase + "/ok", om("method" -> "GET", "headers" -> om()))
    same(apibase + "/ok", Struct.getprop(direct, "url", null))
  }

  // --- a point carries its servers --------------------------------------------

  def pointCarriesTheServersItDeclares(): Unit = {
    val servers = jl(om("url" -> "https://upload.example.test/api/2.0"),
      om("url" -> "https://eu.upload.example.test", "template" -> "https://{region}.upload.example.test",
        "variables" -> om("region" -> "eu")))
    same(servers, new Point(om("servers" -> servers)).servers)
    same(null, new Point(om()).servers)
  }

  // --- apiOrigin without a base -------------------------------------------------

  // A live client of no credential, which a project may require, and of a base
  // where none is given, since the API's own may name a variable.
  private def open(opts: JMap[String, Object]): ProjectNameSDK = {
    val out = om("base" -> apibase, "auth" -> off())
    out.putAll(opts)
    new ProjectNameSDK(SdkTestSupport.atPath(out))
  }

  private def live(opts: JMap[String, Object]): Context = ctxOf(open(if (opts == null) om() else opts), null)

  def apiOriginWithoutABaseNeitherTheBaseNorARelativeServerNamesAnOrigin(): Unit = {
    val client = open(om("base" -> ""))
    check(!Origin.apiOrigin(ctxOf(client, null), apibase + "/x"), "an empty base")
    check(!Origin.apiOrigin(ctxOf(client, om("servers" -> jl(om("url" -> "/relative")))), apibase + "/x"),
      "a relative server without a base")
  }

  def apiOriginWithoutABaseTheUrlADirectCallWasGivenNamesOne(): Unit = {
    val unbased = live(om("base" -> ""))
    unbased.out.put("direct", om("path" -> (otherhost + "/direct"), "query" -> om()))
    check(Origin.apiOrigin(unbased, otherhost + "/elsewhere"), "the direct call's origin")
    check(!Origin.apiOrigin(unbased, apibase + "/elsewhere"), "another origin")
    val based = live(om("base" -> apibase))
    based.out.put("direct", om("path" -> (otherhost + "/direct"), "query" -> om()))
    check(!Origin.apiOrigin(based, otherhost + "/elsewhere"), "a direct call's origin beside a base")
  }

  def trustHoldsAtTheApisOriginsAndWhereARequestThatIsNotBareBegan(): Unit = {
    val client = open(om("base" -> "https://api.example.test"))
    val api = "https://api.example.test/x"
    val files = "https://files.example.test/f"
    val moved = "https://eu.example.test/x"
    val bare = Origin.markBare(files, om("headers" -> om()))
    val declared = om("servers" -> jl(om("url" -> "https://files.example.test")))
    for ((url, first, fetchdef, point, held) <- List(
        (api, api, om(), null, true), (files, api, om(), null, false),
        ("http://api.example.test/x", api, om(), null, false),
        // A chain that comes back, and a server that the operation declares.
        (api, files, om(), null, true), (files, api, om(), declared, true),
        // A request that a feature sent elsewhere, credentials and all.
        (moved, moved, om(), null, true), (files, moved, om(), null, false),
        (files, files, bare, null, false), (api, files, bare, null, true)))
      check(held == Origin.trustHolds(ctxOf(client, point), url, first, fetchdef), url + " after " + first)
  }

  // --- a server a point declares, as the client reaches it --------------------

  private def server(): JMap[String, Object] = om("url" -> "https://eu.files.example.test/v1",
    "template" -> "https://{region}.files.example.test/{version}",
    "variables" -> om("region" -> "eu", "version" -> "v1"))

  private def reached(url: String, missing: String*): Origin.ServerUrl = Origin.ServerUrl(url, missing.toList)

  private def variables(kv: (String, Object)*): JMap[String, Object] = om("server" -> om("variable" -> om(kv*)))

  def serverUrlEachVariableTakesTheServerOptionsValueByItsNameElseItsDefault(): Unit = {
    same(reached("https://eu.files.example.test/v1"), Origin.serverUrl(live(null), server()))
    val named = live(variables("region" -> "us", "other" -> "x"))
    same(reached("https://us.files.example.test/v1"), Origin.serverUrl(named, server()))
    // Without the template, only a variable the URL still names can be given.
    same(reached("https://eu.files.example.test/v1"), Origin.serverUrl(named,
      om("url" -> server().get("url"), "variables" -> server().get("variables"))))
  }

  // A scala map has no inherited entries, so the ts case of a variable on the
  // option's prototype has no counterpart here.
  def serverUrlAVariableWithNeitherIsMissingAndAStandInInTestMode(): Unit = {
    val open = om("url" -> "https://{tenant}.example.test", "variables" -> om())
    same(reached("https://{tenant}.example.test", "tenant"), Origin.serverUrl(live(null), open))
    val mock = ctxOf(ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(om())), null)
    same(reached("https://test-tenant.example.test"), Origin.serverUrl(mock, open))
  }

  def serverUrlARelativeServerResolvesAgainstTheBase(): Unit = {
    val based = live(om("base" -> "https://api.example.test/v2/"))
    same("https://api.example.test/upload", Origin.serverUrl(based, om("url" -> "/upload")).url)
    same("https://api.example.test/v2/upload", Origin.serverUrl(based, om("url" -> "upload")).url)
    same("https://api.example.test/open?next=https://files.example.test/a",
      Origin.serverUrl(based, om("url" -> "/open?next=https://files.example.test/a")).url)
    same("https://api.example.test/v2?version=2",
      Origin.serverUrl(live(om("base" -> "https://api.example.test/v2")), om("url" -> "?version=2")).url)
  }

  def serverUrlAVariableThatOpensTheUrlIsItsOriginGivenHttpsWhereItsValueNamesNoScheme(): Unit = {
    val lead = om("url" -> "https://files.example.test/files", "template" -> "{origin}/files",
      "variables" -> om("origin" -> "files.example.test"))
    same(reached("https://files.example.test/files"), Origin.serverUrl(live(null), lead))
    same("http://localhost:9000/files",
      Origin.serverUrl(live(variables("origin" -> "http://localhost:9000")), lead).url)
    val host = variables("host" -> "eu.example.test:8443")
    host.put("base", "https://api.example.test/v2/")
    same("https://eu.example.test:8443/v1", Origin.serverUrl(live(host), om("url" -> "{host}/v1")).url)
    val path = variables("host" -> "/up")
    path.put("base", "https://api.example.test/v2/")
    same("https://api.example.test/up/v1", Origin.serverUrl(live(path), om("url" -> "{host}/v1")).url)
    same(reached("{host}/v1", "host"), Origin.serverUrl(live(null), om("url" -> "{host}/v1")))
  }

  def serverUrlAVariableWhoseNameHasAHyphenIsFilledToo(): Unit = {
    val box = om("url" -> "https://upload.box.test/api/2.0", "template" -> "https://{box-upload-server}/api/2.0",
      "variables" -> om("box-upload-server" -> "upload.box.test"))
    same(reached("https://upload.box.test/api/2.0"), Origin.serverUrl(live(null), box))
    same("https://eu.box.test/api/2.0",
      Origin.serverUrl(live(variables("box-upload-server" -> "eu.box.test")), box).url)
    same(List("tenant-id"), Origin.serverUrl(live(null), om("url" -> "https://{tenant-id}.example.test")).missing)
  }

  def serverUrlAServerIsAnOriginOfTheApiAsFilledAndNoneWhileAVariableIsMissing(): Unit = {
    val opts = variables("region" -> "us")
    opts.put("base", "https://api.example.test")
    val named = open(opts)
    val point = om("servers" -> jl(server()))
    check(Origin.apiOrigin(ctxOf(named, point), "https://us.files.example.test/f"), "the server as filled")
    check(!Origin.apiOrigin(ctxOf(named, point), "https://eu.files.example.test/f"), "the server's default")
    val unset = open(om("base" -> "https://api.example.test"))
    check(!Origin.apiOrigin(ctxOf(unset, om("servers" -> jl(om("url" -> "https://{tenant}.example.test")))),
      "https://acme.example.test/f"), "a server with a variable missing")
  }

  // --- a wrapper that moves or rebuilds a bare request ------------------------

  // A client whose transport, beneath every feature, is the given wrapper of
  // the client's own.
  private def wrapping(wrap: FetcherFn => FetcherFn): ProjectNameSDK = {
    val opts = SdkTestSupport.credential(KEY, SECRET)
    opts.putAll(om("base" -> apibase, "auth" -> off(),
      "utility" -> om("fetcher" -> wrap((cx, url, fetchdef) => Fetcher.fetcher(cx, url, fetchdef)))))
    new ProjectNameSDK(SdkTestSupport.atPath(opts))
  }

  def bareRequestAWrapperThatMovesItToAnotherUrlOrMethodFailsIt(): Unit = {
    val moved: FetcherFn => FetcherFn = inner => (cx, url, fetchdef) => inner(cx, otherhost + "/moved", fetchdef)
    val posted: FetcherFn => FetcherFn = inner => (cx, url, fetchdef) => {
      val out = new LinkedHashMap[String, Object](fetchdef)
      out.put("method", "POST")
      inner(cx, url, out)
    }
    for ((name, wrap) <- List(("URL", moved), ("method", posted))) {
      arrivals.clear()
      val cx = ctxOf(wrapping(wrap), null)
      val err = refused(Fetcher.bareRequest(cx, declared + "/landed", om("method" -> "GET")))
      same("binary_link_refused", err.code, name)
      check(err.getMessage.contains(name), err.getMessage)
      same(0, arrivals.size, name + ": a refused request was sent")
    }
  }

  def bareRequestAWrapperThatRebuildsItWithoutItsMarkLeavesItBare(): Unit = {
    arrivals.clear()
    val cx = ctxOf(wrapping(inner => (c, url, fetchdef) => inner(c, url, om("method" -> fetchdef.get("method"),
      "headers" -> new LinkedHashMap[String, Object](fetchdef.get("headers").asInstanceOf[JMap[String, Object]])))),
      null)
    same(403, status(Fetcher.bareRequest(cx, declared + "/denied",
      om("method" -> "GET", "headers" -> om("range" -> "bytes=0-9")))))
    val away = at("other")
    same(1, away.size)
    same("bytes=0-9", away.head.headers.get("range"))
    for (name <- List("authorization", "cookie", "x-api-key")) check(away.head.headers.get(name) == null, name)
    check("PROJECTUSERAGENT" != away.head.headers.get("user-agent"), "the SDK's user agent was sent")
    check(cx.out.get("bare") match {
      case held: JList[_] => held.isEmpty
      case _ => false
    }, "the call still holds the record of a finished request: " + cx.out.get("bare"))

    arrivals.clear()
    val added = ctxOf(wrapping(inner => (c, url, fetchdef) => {
      val headers = new LinkedHashMap[String, Object](fetchdef.get("headers").asInstanceOf[JMap[String, Object]])
      headers.put("authorization", "Bearer " + BEARER)
      inner(c, url, om("method" -> fetchdef.get("method"), "headers" -> headers))
    }), null)
    val err = refused(Fetcher.bareRequest(added, declared + "/landed", om("method" -> "GET")))
    same("binary_link_refused", err.code)
    check(err.getMessage.contains("authorization") && !err.getMessage.contains(BEARER), err.getMessage)
    same(0, arrivals.size, "a refused request was sent")
  }

  // A signer as the hmac feature is one, which not every SDK carries: it
  // leaves a bare request alone.
  private def signing(inner: FetcherFn, signed: JList[String]): FetcherFn = (c, url, fetchdef) =>
    if (Origin.bareOf(c, url, fetchdef) != null) inner(c, url, fetchdef)
    else {
      signed.add(url)
      inner(c, url, plus(fetchdef, "x-hmac", "signed"))
    }

  def bareRequestAWrapperThatRebuildsItAndMovesItFailsIt(): Unit = {
    val moves: List[(String, String => String)] =
      List(("adds a query", _ + "?added=1"), ("another host", _ => otherhost + "/moved"))
    for ((label, move) <- moves; added <- List(om(), om("authorization" -> ("Bearer " + BEARER)))) {
      arrivals.clear()
      val signed = new ArrayList[String]()
      val cx = ctxOf(wrapping(inner => (c, url, fetchdef) => {
        val headers = new LinkedHashMap[String, Object](fetchdef.get("headers").asInstanceOf[JMap[String, Object]])
        headers.putAll(added)
        signing(inner, signed)(c, move(url), om("method" -> fetchdef.get("method"), "headers" -> headers))
      }), null)
      val err = refused(Fetcher.bareRequest(cx, declared + "/landed", om("method" -> "GET")))
      same("binary_link_refused", err.code, label)
      check(err.getMessage.contains("URL") && !err.getMessage.contains(BEARER), err.getMessage)
      same(List(), signed.toArray.toList, label + ": a request to another origin was signed")
      same(0, arrivals.size, label + ": a refused request was sent")
    }
  }

  def bareRequestARequestToTheApiBesideOneOfTheSameCallIsTheApis(): Unit = {
    arrivals.clear()
    val signed = new ArrayList[String]()
    val cx = ctxOf(wrapping(inner => {
      val signer = signing(inner, signed)
      (c, url, fetchdef) => {
        same(200, status(signer(c, apibase + "/ok", om("method" -> "GET", "headers" -> om()))))
        signer(c, url, fetchdef)
      }
    }), null)
    same(200, status(Fetcher.bareRequest(cx, declared + "/landed", om("method" -> "GET"))))
    same(List("api /ok signed", "other /landed"), arrivals.toArray(new Array[Arrival](0)).toList
      .map(a => a.where + " " + a.path + (if (a.headers.containsKey("x-hmac")) " signed" else "")))
  }

  def bareRequestThoseThatOneCallSendsAtOnceAreAllKept(): Unit = {
    val client = wrapping(_ => (_, _, _) => om("status" -> Integer.valueOf(200)))
    val pool = java.util.concurrent.Executors.newFixedThreadPool(8)
    try for (_ <- 1 to 100) {
      val cx = ctxOf(client, null)
      val start = new java.util.concurrent.CyclicBarrier(8)
      val urls = (0 until 8).map(i => otherhost + "/" + i)
      val sent = urls.map(url => pool.submit(new java.util.concurrent.Callable[Object] {
        def call(): Object = {
          start.await()
          Fetcher.bareRequest(cx, url, om("method" -> "GET"))
        }
      }))
      sent.foreach(_.get())
      for (url <- urls) {
        val bare = Origin.bareOf(cx, url, om())
        check(bare != null && url == bare.get("url"), "its request is lost: " + url)
      }
    }
    finally pool.shutdown()
  }

  // --- what a client sends to another origin, through its operations ----------

  private val OPS = List("load", "list", "create", "update", "patch", "remove")

  private def answer(): JMap[String, Object] = {
    val json: Supplier[Object] = () => om()
    om("status" -> Integer.valueOf(200), "statusText" -> "OK",
      "headers" -> om("content-type" -> "application/json"), "json" -> json)
  }

  private def call(client: ProjectNameSDK, op: Op): Object = {
    val ent =
      try op.accessor.invoke(client, Seq[Object](null)*).asInstanceOf[SdkEntity]
      catch { case ite: InvocationTargetException => throw ite.getCause }
    val arg = new LinkedHashMap[String, Object]()
    op.op match {
      case "load" => ent.load(arg, null)
      case "list" => ent.list(arg, null)
      case "create" => ent.create(arg, null)
      case "update" => ent.update(arg, null)
      case "patch" => ent.patch(arg, null)
      case _ => ent.remove(arg, null)
    }
  }

  private def accessors(client: ProjectNameSDK): List[Method] =
    client.getClass.getMethods.toList
      .filter(m => 1 == m.getParameterCount && classOf[JMap[?, ?]].isAssignableFrom(m.getParameterTypes()(0)) &&
        classOf[SdkEntity].isAssignableFrom(m.getReturnType) && Modifier.isPublic(m.getModifiers))
      .sortBy(_.getName)

  private lazy val found: Map[Boolean, Option[Op]] =
    List(false, true).map(bodiless => bodiless -> usable(bodiless)).toMap

  // An operation of this SDK that the API answers with no arguments, or one
  // that also sends no body, found by driving each in turn, since no case
  // names an entity.
  private def usable(bodiless: Boolean): Option[Op] = {
    val probe = client()
    val ops = for (opname <- OPS; accessor <- accessors(probe)) yield Op(accessor, opname)
    ops.find { op =>
      arrivals.clear()
      (try {
        call(client(), op)
        true
      }
      catch { case _: Throwable => false }) && 1 == arrivals.size && (!bodiless || arrivals.get(0).body.isEmpty)
    }
  }

  private def op(): Op =
    found(false).getOrElse(throw new Skip("no operation of this SDK completes with no arguments"))

  // A redirect to another origin is not followed with a body, which every
  // operation of a GraphQL API sends.
  private def hopping(): Op = found(true).getOrElse(
    throw new Skip("no operation of this SDK completes with no arguments and sends no body"))

  // The path an operation adds to its server's own: none for a GraphQL one.
  private def route(op: Op): String = {
    arrivals.clear()
    call(bearing(apibase + "/control", null, null, null), op)
    val path = at("api").head.path
    check(path.startsWith("/control"), path)
    path.substring("/control".length)
  }

  // The point each call selects, with the server added, as a model that
  // declares it for the operation would give.
  private def serving(server: JMap[String, Object]): Context => JMap[String, Object] = (cx: Context) => {
    val point = new LinkedHashMap[String, Object](MakePoint.makePoint(cx))
    point.put("servers", jl(server))
    cx.point = point
    point
  }

  private def headers(route: String): JMap[String, Object] = {
    val out = om("x-opt" -> OPT, "cookie" -> CRUMB)
    if (route != null) out.put("x-origin-route", route)
    out
  }

  // A live client, its credential placed where this SDK places one, beside a
  // header and a cookie set as options. Without a base it has none, whatever
  // the model's default.
  private def bearing(base: String, route: String, server: JMap[String, Object],
      extra: JMap[String, Object]): ProjectNameSDK = {
    val opts = SdkTestSupport.credential(BEARER, SECRET)
    opts.put("headers", headers(route))
    opts.put("base", if (base == null) "" else base)
    if (server != null) opts.put("utility", om("makePoint" -> serving(server)))
    if (extra != null) opts.putAll(extra)
    sdk(opts)
  }

  // The headers this client sends the API that carry a credential, and its
  // cookie, which a scheme may place one beside.
  private def credentials(client: ProjectNameSDK): JMap[String, Object] = {
    val cx = ctxOf(client, null)
    val out = new TreeMap[String, Object]()
    val prepared = client.prepare(om("path" -> "/ok", "method" -> "GET"))
    prepared.get("headers").asInstanceOf[JMap[String, Object]].forEach((name, value) => value match {
      case s: String if "cookie".equalsIgnoreCase(name) || cx.utility.cleanSecret(cx, "x-probe", s) =>
        out.put(name.toLowerCase(java.util.Locale.ROOT), s)
      case _ =>
    })
    check(replaced() || String.valueOf(out.get("cookie")).contains(CRUMB), String.valueOf(out.get("cookie")))
    out
  }

  private def carries(got: Arrival, credentials: JMap[String, Object]): Unit = {
    credentials.forEach((name, value) => same(value, got.headers.get(name), name))
    same(OPT, got.headers.get("x-opt"))
  }

  def clientDirectWithAnAbsoluteUrlAndNoBaseSendsTheCredentialToThatOrigin(): Unit = {
    arrivals.clear()
    val client = bearing(null, null, null, null)
    val res = client.direct(om("path" -> (otherhost + "/direct"), "method" -> "GET"))
    same(java.lang.Boolean.TRUE, res.get("ok"), String.valueOf(res))
    same(0, at("api").size)
    same(1, at("other").size)
    same(otherhost.substring(7), at("other").head.host)
    carries(at("other").head, credentials(client))
  }

  def clientDirectWithAnAbsoluteUrlAndABaseStaysOnTheBaseOrigin(): Unit = {
    arrivals.clear()
    bearing(apibase, null, null, null).direct(om("path" -> (otherhost + "/direct"), "method" -> "GET"))
    same(0, at("other").size)
    same(1, at("api").size)
    check(at("api").head.path.endsWith("/direct"), at("api").head.path)
  }

  def clientAnOperationRedirectedToItsPointsDeclaredServerCarriesTheCredential(): Unit = {
    val o = hopping()
    arrivals.clear()
    val client = bearing(apibase, "declared", om("url" -> declared), null)
    call(client, o)
    val got = at("other")
    same(List(declared.substring(7) + "/landed"), got.map(a => a.host + a.path))
    carries(got.head, credentials(client))
  }

  def clientAnOperationThatDeclaresAServerGoesToItUnlessTheCallerGivesABase(): Unit = {
    val o = op()
    arrivals.clear()
    val served = bearing(null, null, om("url" -> declared), null)
    call(served, o)
    val got = at("other")
    same(1, got.size)
    same(declared.substring(7), got.head.host)
    same(0, at("api").size)
    carries(got.head, credentials(served))

    arrivals.clear()
    call(bearing(apibase, null, om("url" -> declared), null), o)
    same(1, at("api").size)
    same(0, at("other").size)
  }

  def clientAServerVariableTakesTheServerOptionAndACallFailsWhereItHasNoValue(): Unit = {
    val o = op()
    val route = this.route(o)
    arrivals.clear()
    call(bearing(null, null, om("url" -> (declared + "/{ver}")), variables("ver" -> "v9")), o)
    val got = at("other")
    same(1, got.size)
    same("/v9" + route, got.head.path)

    arrivals.clear()
    val unset = bearing(null, null, om("url" -> (declared + "/{ver}")), null)
    val err = refused(call(unset, o))
    same("server_var_required", err.code)
    check(err.getMessage.contains("'ver'") &&
      err.getMessage.contains(OptionUtility.path("server.variable")), err.getMessage)
    same(0, arrivals.size)
  }

  def clientTheServerVariableOptionsOwnDefaultFillsAServerUnlessTheCallerSetsTheOption(): Unit = {
    val entry = OptionUtility.OPTION.get("server.variable")
    val first = (if (entry == null) null else entry.default) match {
      case m: JMap[_, _] if !m.isEmpty => m.asInstanceOf[JMap[String, Object]].entrySet().iterator().next()
      case _ => throw new Skip("the server.variable option has no default in this SDK's model")
    }
    val served = om("url" -> (declared + "/{" + first.getKey + "}"))
    val o = op()
    val route = this.route(o)

    arrivals.clear()
    call(bearing(null, null, served, null), o)
    same(1, at("other").size)
    same("/" + first.getValue + route, at("other").head.path)

    arrivals.clear()
    call(bearing(null, null, served, variables(first.getKey -> "given-value")), o)
    same(1, at("other").size)
    same("/given-value" + route, at("other").head.path)

    arrivals.clear()
    val other = bearing(null, null, served, variables(("not-" + first.getKey) -> "v9"))
    val err = refused(call(other, o))
    same("server_var_required", err.code)
    check(err.getMessage.contains("'" + first.getKey + "'"), err.getMessage)
    same(0, arrivals.size)
  }

  def clientTheCheckOfABareRequestSitsInFrontOfACallersTransportAndTheMock(): Unit = {
    val sent = Collections.synchronizedList(new ArrayList[String]())
    val mine: FetcherFn = (c, url, fetchdef) => {
      sent.add(url + " " + fetchdef.get("headers"))
      answer()
    }
    def built(): JMap[String, Object] = {
      val fetchdef = om("method" -> "GET", "headers" -> om("range" -> "bytes=0-9"))
      fetchdef.put("bare", JMap.of[String, Object]("url", declared + "/file", "method", "GET",
        "headers", JMap.of[String, Object]("range", "bytes=0-9")))
      fetchdef
    }
    val clients = List(bearing(apibase, null, null, om("utility" -> om("fetcher" -> mine))),
      ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(om())))
    for (client <- clients) {
      val cx = client.getUtility().makeContext(om("opname" -> "direct"), client.getRootCtx())
      val added = built()
      added.get("headers").asInstanceOf[JMap[String, Object]].put("authorization", "Bearer " + BEARER)
      for ((url, fetchdef) <- List((declared + "/file", added), (otherhost + "/file", built()))) {
        val err = refused(client.getUtility().fetcher(cx, url, fetchdef))
        same("binary_link_refused", err.code, url)
      }
    }
    same(List(), sent.toArray.toList)
    val cx = clients.head.getUtility().makeContext(om("opname" -> "direct"), clients.head.getRootCtx())
    same(200, status(clients.head.getUtility().fetcher(cx, declared + "/file", built())))
    same(List(declared + "/file {range=bytes=0-9}"), sent.toArray.toList)
  }

  def clientRedirectedElsewhereOrFromAPointThatDeclaresNoServerItCarriesNoneButTheHeadersOption(): Unit = {
    val o = hopping()
    for (client <- List(bearing(apibase, "elsewhere", om("url" -> declared), null),
        bearing(apibase, "declared", null, null))) {
      arrivals.clear()
      val credentials = this.credentials(client)
      call(client, o)
      val got = at("other")
      same(1, got.size)
      credentials.keySet().forEach(name => check(got.head.headers.get(name) == null, name))
      check(got.head.headers.get("cookie") == null, "the cookie was sent")
      same(OPT, got.head.headers.get("x-opt"))
    }
  }

  def main(args: Array[String]): Unit = {
    val api = listener("api")
    val other = listener("other")
    apibase = "http://127.0.0.1:" + api.getAddress.getPort
    declared = "http://127.0.0.1:" + other.getAddress.getPort
    otherhost = "http://localhost:" + other.getAddress.getPort

    val cases: List[(String, () => Unit)] = List(
      "apiOriginTheBaseAServerThePointDeclaresAndALinksOriginAreTheApis" ->
        (() => apiOriginTheBaseAServerThePointDeclaresAndALinksOriginAreTheApis()),
      "apiOriginAnotherPointsServerAnotherHostAndAnUnreadableUrlAreNot" ->
        (() => apiOriginAnotherPointsServerAnotherHostAndAnUnreadableUrlAreNot()),
      "bareRequestAnotherOriginIsSentNothingOfTheClients" ->
        (() => bareRequestAnotherOriginIsSentNothingOfTheClients()),
      "bareRequestACredentialTheLinkStatesIsSentAsStatedAndMaskedFromThenOn" ->
        (() => bareRequestACredentialTheLinkStatesIsSentAsStatedAndMaskedFromThenOn()),
      "bareRequestACredentialTheLinkStatesEndsWithItsCall" ->
        (() => bareRequestACredentialTheLinkStatesEndsWithItsCall()),
      "bareRequestARedirectedOneKeepsItsCredentialOnItsOwnOrigin" ->
        (() => bareRequestARedirectedOneKeepsItsCredentialOnItsOwnOrigin()),
      "bareRequestAStreamBodyReachesAnotherOriginWithItsBytes" ->
        (() => bareRequestAStreamBodyReachesAnotherOriginWithItsBytes()),
      "bareRequestAWrapperThatAddsChangesOrRespellsAHeaderFailsIt" ->
        (() => bareRequestAWrapperThatAddsChangesOrRespellsAHeaderFailsIt()),
      "bareRequestHeadersHandedOnInAnotherCarrierAreReadOrRefused" ->
        (() => bareRequestHeadersHandedOnInAnotherCarrierAreReadOrRefused()),
      "redirectAHopToTheServerThePointDeclaresKeepsTheCredential" ->
        (() => redirectAHopToTheServerThePointDeclaresKeepsTheCredential()),
      "redirectTheSamePathAtAnotherHostOrFromAPointThatDeclaresNoServerCarriesNone" ->
        (() => redirectTheSamePathAtAnotherHostOrFromAPointThatDeclaresNoServerCarriesNone()),
      "redirectWhatOneNamesIsMaskedForItsCallAndTheClientKeepsNone" ->
        (() => redirectWhatOneNamesIsMaskedForItsCallAndTheClientKeepsNone()),
      "redirectTheAnswerNamesTheUrlItCameFrom" -> (() => redirectTheAnswerNamesTheUrlItCameFrom()),
      "pointCarriesTheServersItDeclares" -> (() => pointCarriesTheServersItDeclares()),
      "apiOriginWithoutABaseNeitherTheBaseNorARelativeServerNamesAnOrigin" ->
        (() => apiOriginWithoutABaseNeitherTheBaseNorARelativeServerNamesAnOrigin()),
      "apiOriginWithoutABaseTheUrlADirectCallWasGivenNamesOne" ->
        (() => apiOriginWithoutABaseTheUrlADirectCallWasGivenNamesOne()),
      "trustHoldsAtTheApisOriginsAndWhereARequestThatIsNotBareBegan" ->
        (() => trustHoldsAtTheApisOriginsAndWhereARequestThatIsNotBareBegan()),
      "serverUrlEachVariableTakesTheServerOptionsValueByItsNameElseItsDefault" ->
        (() => serverUrlEachVariableTakesTheServerOptionsValueByItsNameElseItsDefault()),
      "serverUrlAVariableWithNeitherIsMissingAndAStandInInTestMode" ->
        (() => serverUrlAVariableWithNeitherIsMissingAndAStandInInTestMode()),
      "serverUrlARelativeServerResolvesAgainstTheBase" -> (() => serverUrlARelativeServerResolvesAgainstTheBase()),
      "serverUrlAVariableThatOpensTheUrlIsItsOriginGivenHttpsWhereItsValueNamesNoScheme" ->
        (() => serverUrlAVariableThatOpensTheUrlIsItsOriginGivenHttpsWhereItsValueNamesNoScheme()),
      "serverUrlAVariableWhoseNameHasAHyphenIsFilledToo" -> (() => serverUrlAVariableWhoseNameHasAHyphenIsFilledToo()),
      "serverUrlAServerIsAnOriginOfTheApiAsFilledAndNoneWhileAVariableIsMissing" ->
        (() => serverUrlAServerIsAnOriginOfTheApiAsFilledAndNoneWhileAVariableIsMissing()),
      "bareRequestAWrapperThatMovesItToAnotherUrlOrMethodFailsIt" ->
        (() => bareRequestAWrapperThatMovesItToAnotherUrlOrMethodFailsIt()),
      "bareRequestAWrapperThatRebuildsItWithoutItsMarkLeavesItBare" ->
        (() => bareRequestAWrapperThatRebuildsItWithoutItsMarkLeavesItBare()),
      "bareRequestAWrapperThatRebuildsItAndMovesItFailsIt" ->
        (() => bareRequestAWrapperThatRebuildsItAndMovesItFailsIt()),
      "bareRequestARequestToTheApiBesideOneOfTheSameCallIsTheApis" ->
        (() => bareRequestARequestToTheApiBesideOneOfTheSameCallIsTheApis()),
      "bareRequestThoseThatOneCallSendsAtOnceAreAllKept" -> (() => bareRequestThoseThatOneCallSendsAtOnceAreAllKept()),
      "clientDirectWithAnAbsoluteUrlAndNoBaseSendsTheCredentialToThatOrigin" ->
        (() => clientDirectWithAnAbsoluteUrlAndNoBaseSendsTheCredentialToThatOrigin()),
      "clientDirectWithAnAbsoluteUrlAndABaseStaysOnTheBaseOrigin" ->
        (() => clientDirectWithAnAbsoluteUrlAndABaseStaysOnTheBaseOrigin()),
      "clientAnOperationRedirectedToItsPointsDeclaredServerCarriesTheCredential" ->
        (() => clientAnOperationRedirectedToItsPointsDeclaredServerCarriesTheCredential()),
      "clientAnOperationThatDeclaresAServerGoesToItUnlessTheCallerGivesABase" ->
        (() => clientAnOperationThatDeclaresAServerGoesToItUnlessTheCallerGivesABase()),
      "clientAServerVariableTakesTheServerOptionAndACallFailsWhereItHasNoValue" ->
        (() => clientAServerVariableTakesTheServerOptionAndACallFailsWhereItHasNoValue()),
      "clientTheServerVariableOptionsOwnDefaultFillsAServerUnlessTheCallerSetsTheOption" ->
        (() => clientTheServerVariableOptionsOwnDefaultFillsAServerUnlessTheCallerSetsTheOption()),
      "clientTheCheckOfABareRequestSitsInFrontOfACallersTransportAndTheMock" ->
        (() => clientTheCheckOfABareRequestSitsInFrontOfACallersTransportAndTheMock()),
      "clientRedirectedElsewhereOrFromAPointThatDeclaresNoServerItCarriesNoneButTheHeadersOption" ->
        (() => clientRedirectedElsewhereOrFromAPointThatDeclaresNoServerItCarriesNoneButTheHeadersOption()),
    )
    var passed = 0
    var skipped = 0
    val failures = new ArrayList[String]()
    val config = Struct.jsonify(Config.sharedConfig())
    try {
      for ((name, body) <- cases) {
        try {
          body()
          passed += 1
        }
        catch {
          case s: Skip =>
            skipped += 1
            println("SKIP " + name + ": " + s.getMessage)
          case e: Throwable => failures.add(name + ": " + e)
        }
      }
    }
    finally {
      api.stop(0)
      other.stop(0)
    }
    // Every client reads one config, so a case that wrote into it changed
    // what each client after it read.
    if (config != Struct.jsonify(Config.sharedConfig())) {
      failures.add("sharedConfig: a case changed the config every client shares")
    }
    println("origin: passed " + passed + " of " + cases.size + ", skipped " + skipped + ", failed " + failures.size())
    failures.forEach(f => println("  FAIL " + f))
    if (!failures.isEmpty) System.exit(1)
  }
}
