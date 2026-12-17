// The origin rule: the API's credentials go only to the API's origins, and a
// bare request to any other carries nothing of the client's. Through the
// client's own fetcher, against two listeners. No case names an entity of
// this SDK's model.

import java.io.ByteArrayInputStream
import java.net.InetSocketAddress
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, Collections, HashMap, List => JList, Map => JMap, TreeMap}
import java.util.function.{BiFunction, Supplier}

import com.sun.net.httpserver.{HttpExchange, HttpServer}

import SCALAPACKAGE.core.{Context, FetcherFn, ProjectNameSDK, SdkError}
import SCALAPACKAGE.utility.{Fetcher, Origin}
import SCALAPACKAGE.utility.struct.Struct

object SdkOriginTestMain {

  private val KEY = "APIKEY-canary-k4f8w2"
  private val BEARER = "BEARER-canary-b7d2x5"
  private val OPT = "OPTION-canary-o5h3j7"
  private val COOKIE = "COOKIE-canary-c2m8l6"
  private val STATED = "STATED-canary-l1k5m3"

  final case class Arrival(where: String, host: String, method: String, path: String,
    headers: JMap[String, String], body: String)

  private val arrivals = Collections.synchronizedList(new ArrayList[Arrival]())

  private var apibase = ""
  // One listener, reached by two names: a declared server, and another host.
  private var declared = ""
  private var otherhost = ""

  private def om(kv: (String, Object)*): JMap[String, Object] = SdkTestSupport.om(kv*)
  private def jl(xs: Object*): JList[Object] = SdkTestSupport.jl(xs*)

  private def listener(where: String): HttpServer = {
    val one = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0)
    one.createContext("/", (ex: HttpExchange) => {
      val body = new String(ex.getRequestBody.readAllBytes(), StandardCharsets.UTF_8)
      val headers = new TreeMap[String, String]()
      ex.getRequestHeaders.entrySet().forEach(h =>
        headers.put(h.getKey.toLowerCase(java.util.Locale.ROOT), String.join(", ", h.getValue)))
      val path = ex.getRequestURI.getPath
      arrivals.add(Arrival(where, headers.get("host"), ex.getRequestMethod, path, headers, body))
      val location = (where, path) match {
        case ("api", "/up") => declared + "/landed"
        case ("api", "/up-other") => otherhost + "/landed"
        case ("other", "/hop") => otherhost + "/landed"
        case ("other", "/hop-same") => "/landed"
        case _ => null
      }
      if (location != null) {
        ex.getResponseHeaders.set("location", location)
        ex.sendResponseHeaders(if ("api" == where) 307 else 302, -1)
      }
      else {
        val out = "{}".getBytes(StandardCharsets.UTF_8)
        val head = "HEAD" == ex.getRequestMethod
        ex.getResponseHeaders.set("content-type", "application/json")
        ex.sendResponseHeaders(if ("/denied" == path) 403 else 200, if (head) -1 else out.length.toLong)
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

  // A live client of the API listener, its credential placed where this SDK
  // places one, beside a header and a cookie set as options.
  private def client(extra: (String, Object)*): ProjectNameSDK = {
    val opts = om("base" -> apibase, "apikey" -> KEY,
      "headers" -> om("x-opt" -> OPT, "cookie" -> ("sid=" + COOKIE)))
    extra.foreach { case (k, v) => opts.put(k, v) }
    val keyed = SdkTestSupport.keyed(opts)
    new ProjectNameSDK(SdkTestSupport.atPath(if (keyed != null) keyed else SdkTestSupport.signed(opts)))
  }

  private def ctx(client: ProjectNameSDK, point: JMap[String, Object]): Context = {
    val ctxmap = om("opname" -> "load")
    if (point != null) ctxmap.put("point", point)
    client.getUtility().makeContext(ctxmap, client.getRootCtx())
  }

  private def status(res: Object): Int = Struct.getprop(res, "status", null) match {
    case n: Number => n.intValue
    case _ => -1
  }

  private def stated(): JMap[String, Object] =
    om("Content-Type" -> "application/octet-stream", "Range" -> "bytes=0-9")

  private def refused(run: => Object): SdkError =
    try { run; null }
    catch { case err: SdkError => err }

  private def apiHeaders(): JMap[String, Object] = om("authorization" -> ("Bearer " + BEARER),
    "x-api-key" -> KEY, "cookie" -> ("sid=" + COOKIE), "x-opt" -> OPT)

  private def declares(): JMap[String, Object] = om("servers" -> jl(om("url" -> (declared + "/api/2.0"))))

  // A test-only wrapper beneath every feature, through options.utility: it
  // changes what reaches the base transport, which a recording system.fetch
  // stands in for the network beneath.
  private def wrapped(change: JMap[String, Object] => Object, sent: JList[String]): ProjectNameSDK = {
    val recorder: BiFunction[String, JMap[String, Object], Object] = (url: String, _: JMap[String, Object]) => {
      sent.add(url)
      val json: Supplier[Object] = () => om()
      om("status" -> Integer.valueOf(200), "statusText" -> "OK",
        "headers" -> om("content-type" -> "application/json"), "json" -> json)
    }
    val wrapper: FetcherFn = (cx, url, fetchdef) =>
      Fetcher.fetcher(cx, url, change(fetchdef).asInstanceOf[JMap[String, Object]])
    new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> apibase, "apikey" -> KEY, "auth" -> null,
      "system" -> om("fetch" -> recorder), "utility" -> om("fetcher" -> wrapper))))
  }

  private def headed(fetchdef: JMap[String, Object], headers: Object): JMap[String, Object] = {
    val out = new java.util.LinkedHashMap[String, Object](fetchdef)
    out.put("headers", headers)
    out
  }

  private def plus(fetchdef: JMap[String, Object], name: String, value: Object): JMap[String, Object] = {
    val headers = new java.util.LinkedHashMap[String, Object](fetchdef.get("headers").asInstanceOf[JMap[String, Object]])
    headers.put(name, value)
    headed(fetchdef, headers)
  }

  def main(args: Array[String]): Unit = {
    val api = listener("api")
    val other = listener("other")
    apibase = "http://127.0.0.1:" + api.getAddress.getPort
    declared = "http://127.0.0.1:" + other.getAddress.getPort
    otherhost = "http://localhost:" + other.getAddress.getPort
    val rep = new SdkTestReport()

    try {
      rep.scope("apiOrigin.theApis") {
        val client = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(om("base" -> "https://api.example.test/v1")))
        val none = ctx(client, null)
        for (url <- List("https://api.example.test/v2/x", "https://API.example.test",
            "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d")) {
          rep.check("apiOrigin.base", Origin.apiOrigin(none, url), url)
        }
        val point = om("servers" -> jl(om("url" -> "https://upload.example.test/api/2.0"),
          om("url" -> "https://{region}.example.test")))
        rep.check("apiOrigin.server", Origin.apiOrigin(ctx(client, point), "https://upload.example.test/v1/x"),
          "a server the point declares is the API's")
        rep.check("apiOrigin.link", Origin.apiOrigin(none, "https://files.example.test/a/b",
          om("origins" -> jl("https://files.example.test"))), "a link's origin is the API's")
      }

      rep.scope("apiOrigin.notTheApis") {
        val client = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(om("base" -> "https://api.example.test/v1")))
        val none = ctx(client, null)
        val urls: List[Object] = List("http://api.example.test/v1/x", "https://api.example.test:8443/v1/x",
          "https://upload.example.test/v1/x", "https://example.test/v1", "https://api.example.test.evil.test/v1",
          "https://user:pw@api.example.test.evil.test/", "//api.example.test/x", "/v1/x", "v1/x", "",
          "not a url", "file:///etc/passwd", Integer.valueOf(42), null)
        for (url <- urls) rep.check("apiOrigin.not", !Origin.apiOrigin(none, url), String.valueOf(url))

        val pointed = ctx(client, om("servers" -> jl(om("url" -> "https://upload.example.test/api/2.0"),
          om("url" -> "https://{region}.example.test"))))
        rep.check("apiOrigin.otherPoint", !Origin.apiOrigin(ctx(client, om("servers" -> jl())),
          "https://upload.example.test/v1/x"), "another point's server")
        rep.check("apiOrigin.scheme", !Origin.apiOrigin(pointed, "http://upload.example.test/v1/x"), "another scheme")
        rep.check("apiOrigin.variable", !Origin.apiOrigin(pointed, "https://eu.example.test/x"),
          "a server still naming a variable")
        rep.check("apiOrigin.noLink", !Origin.apiOrigin(none, "https://files.example.test/a", om("origins" -> jl())),
          "a link that declares no origin")
        rep.check("apiOrigin.linkPort", !Origin.apiOrigin(none, "https://files.example.test:444/a",
          om("origins" -> jl("https://files.example.test"))), "another port of a link's origin")

        val local = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(om("base" -> declared)))
        rep.check("apiOrigin.local", Origin.apiOrigin(ctx(local, null), declared + "/x"), "the base")
        rep.check("apiOrigin.names", !Origin.apiOrigin(ctx(local, null), otherhost + "/x"),
          "127.0.0.1 and localhost are two origins")
      }

      rep.scope("bareRequest.nothingOfTheClients") {
        arrivals.clear()
        val c = client()
        val cx = ctx(c, null)

        // The control: the API is sent the options' header and cookie, and the
        // credential where this SDK places one.
        val prepared = c.prepare(om("path" -> "/ok"))
        val canaries = scala.collection.mutable.ListBuffer(KEY, OPT, COOKIE)
        prepared.get("headers").asInstanceOf[JMap[String, Object]].values().forEach(v => v match {
          case s: String if cx.utility.cleanSecret(cx, "x-probe", s) => canaries += s
          case _ =>
        })
        rep.eqI("bare.control", 200, status(cx.utility.fetcher(cx, String.valueOf(prepared.get("url")), prepared)))
        val control = at("api").head
        rep.eq("bare.control.opt", OPT, control.headers.get("x-opt"))
        rep.check("bare.control.cookie", String.valueOf(control.headers.get("cookie")).contains(COOKIE),
          "the API was not sent the cookie")
        for (canary <- canaries.drop(3)) {
          rep.check("bare.control.credential", control.headers.containsValue(canary), "the API was not sent " + canary)
        }

        for (method <- List("GET", "HEAD", "PUT")) {
          val spec = om("method" -> method, "headers" -> stated())
          if ("PUT" == method) spec.put("body", "BYTES")
          rep.eqI("bare.denied " + method, 403, status(Fetcher.bareRequest(cx, declared + "/denied", spec)))
        }
        val away = at("other")
        rep.eqI("bare.sent", 3, away.size)
        for (a <- away) {
          rep.eq("bare.type " + a.method, "application/octet-stream", a.headers.get("content-type"))
          rep.eq("bare.range " + a.method, "bytes=0-9", a.headers.get("range"))
          rep.check("bare.agent " + a.method, "PROJECTUSERAGENT" != a.headers.get("user-agent"),
            "the SDK's user agent was sent")
          for (name <- List("authorization", "cookie", "x-opt", "x-api-key")) {
            rep.check("bare.header " + a.method + " " + name, a.headers.get(name) == null, "sent " + name)
          }
          for (canary <- canaries) {
            rep.check("bare.canary " + a.method, !(a.headers.toString.contains(canary) || a.path.contains(canary)),
              a.method + " carries " + canary)
          }
        }
      }

      rep.scope("bareRequest.stated") {
        arrivals.clear()
        val cx = ctx(client("auth" -> null), null)
        rep.check("bare.stated.before", !cx.utility.cleanSecret(cx, "x-note", "Token " + STATED),
          "masked before it was stated")
        rep.eqI("bare.stated.sent", 200, status(Fetcher.bareRequest(cx, declared + "/landed", om("method" -> "GET",
          "headers" -> om("authorization" -> ("Token " + STATED), "x-amz-meta-note" -> "kept")))))
        val a = at("other").head
        rep.eq("bare.stated.credential", "Token " + STATED, a.headers.get("authorization"))
        rep.eq("bare.stated.other", "kept", a.headers.get("x-amz-meta-note"))
        rep.check("bare.stated.masked", cx.utility.cleanSecret(cx, "x-note", "Token " + STATED),
          "the stated credential is not masked")
        rep.check("bare.stated.clean", !String.valueOf(cx.utility.clean(cx, om("note" -> ("the token is " + STATED))))
          .contains(STATED), "the stated token is not masked")
      }

      rep.scope("bareRequest.redirected") {
        arrivals.clear()
        val cx = ctx(client("auth" -> null), null)
        for (path <- List("/hop-same", "/hop")) {
          rep.eqI("bare.redirect " + path, 200, status(Fetcher.bareRequest(cx, declared + path,
            om("method" -> "GET", "headers" -> om("authorization" -> ("Token " + STATED))))))
        }
        val seen = at("other").map { a =>
          rep.check("bare.redirect.agent " + a.path, "PROJECTUSERAGENT" != a.headers.get("user-agent"),
            "the SDK's user agent was sent")
          a.host + a.path + " " + a.headers.getOrDefault("authorization", "-")
        }
        val one = declared.substring(7)
        val two = otherhost.substring(7)
        rep.eq("bare.redirect.hops", List(one + "/hop-same Token " + STATED, one + "/landed Token " + STATED,
          one + "/hop Token " + STATED, two + "/landed -").mkString(" | "), seen.mkString(" | "))
      }

      rep.scope("bareRequest.stream") {
        arrivals.clear()
        val cx = ctx(client("auth" -> null), null)
        rep.eqI("bare.stream", 200, status(Fetcher.bareRequest(cx, declared + "/landed", om("method" -> "PUT",
          "headers" -> om("content-type" -> "application/octet-stream"),
          "body" -> new ByteArrayInputStream("STREAMED-BYTES".getBytes(StandardCharsets.UTF_8))))))
        rep.eqI("bare.stream.sent", 1, at("other").size)
        rep.check("bare.stream.agent", "PROJECTUSERAGENT" != at("other").head.headers.get("user-agent"),
          "the SDK's user agent was sent")
        rep.eq("bare.stream.bytes", "STREAMED-BYTES", at("other").head.body)
      }

      rep.scope("bareRequest.changed") {
        val changes: List[(String, JMap[String, Object] => Object)] = List(
          ("x-added", d => plus(d, "x-added", "added-value")),
          ("x-added ", d => { d.get("headers").asInstanceOf[JMap[String, Object]].put("X-Added", "added-value"); d }),
          ("range", d => plus(d, "range", "bytes=0-99999")),
          ("range ", d => plus(d, "range", null)),
          ("authorization", d => plus(d, "Authorization", "Bearer " + BEARER)),
        )
        for ((label, change) <- changes) {
          val name = label.trim
          val sent = Collections.synchronizedList(new ArrayList[String]())
          val cx = ctx(wrapped(change, sent), null)
          for (method <- List("GET", "HEAD", "PUT")) {
            val headers = stated()
            headers.put("authorization", "Token " + STATED)
            val spec = om("method" -> method, "headers" -> headers)
            if ("PUT" == method) spec.put("body", "BYTES")
            val err = refused(Fetcher.bareRequest(cx, declared + "/landed", spec))
            rep.check("bare.changed " + label + method, err != null, "expected a refusal")
            if (err != null) {
              rep.eq("bare.changed.code " + label + method, "binary_link_refused", err.code)
              rep.check("bare.changed.name " + label + method, err.getMessage.contains(name), err.getMessage)
              for (value <- List("added-value", "99999", BEARER, STATED)) {
                rep.check("bare.changed.value " + label + method, !err.getMessage.contains(value), err.getMessage)
              }
            }
          }
          rep.eq("bare.changed.unsent " + label, "[]", sent.toString)
          cx.utility.fetcher(cx, apibase + "/ok", om("method" -> "GET", "headers" -> om("x-opt" -> OPT)))
          rep.eq("bare.changed.api " + label, "[" + apibase + "/ok]", sent.toString)
        }
      }

      rep.scope("bareRequest.carriers") {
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
          ("an immutable map", h => JMap.copyOf(withAuth(new java.util.LinkedHashMap[String, Object](h),
            "authorization"))),
          ("a scala map", _ => Map("authorization" -> ("Bearer " + BEARER))),
          ("a list of pairs", _ => jl(jl("authorization", "Bearer " + BEARER))),
          ("text", _ => "authorization: Bearer " + BEARER),
          ("a value that is not text", h => {
            val out = new java.util.LinkedHashMap[String, Object](h)
            out.put("authorization", jl("Bearer " + BEARER))
            out
          }),
        )
        for ((label, carrier) <- carriers) {
          val sent = Collections.synchronizedList(new ArrayList[String]())
          val cx = ctx(wrapped(d => headed(d, carrier(d.get("headers").asInstanceOf[JMap[String, Object]])), sent), null)
          val err = refused(Fetcher.bareRequest(cx, declared + "/landed", om("method" -> "GET", "headers" -> stated())))
          rep.check("bare.carrier " + label, err != null, "expected a refusal")
          if (err != null) {
            rep.eq("bare.carrier.code " + label, "binary_link_refused", err.code)
            rep.check("bare.carrier.value " + label, !err.getMessage.contains(BEARER), err.getMessage)
            rep.check("bare.carrier.why " + label, err.getMessage.contains("authorization") ||
              err.getMessage.contains("cannot be read"), err.getMessage)
          }
          rep.eq("bare.carrier.unsent " + label, "[]", sent.toString)
        }
      }

      rep.scope("redirect.declaredServer") {
        arrivals.clear()
        val cx = ctx(client("auth" -> null), declares())
        rep.eqI("redirect.declared", 200, status(cx.utility.fetcher(cx, apibase + "/up",
          om("method" -> "GET", "headers" -> apiHeaders()))))
        val landed = at("other")
        rep.eqI("redirect.declared.sent", 1, landed.size)
        if (landed.nonEmpty) {
          rep.eq("redirect.declared.host", declared.substring(7), landed.head.host)
          rep.eq("redirect.declared.authorization", "Bearer " + BEARER, landed.head.headers.get("authorization"))
          rep.eq("redirect.declared.key", KEY, landed.head.headers.get("x-api-key"))
          rep.eq("redirect.declared.cookie", "sid=" + COOKIE, landed.head.headers.get("cookie"))
          rep.eq("redirect.declared.opt", OPT, landed.head.headers.get("x-opt"))
        }
      }

      rep.scope("redirect.elsewhere") {
        for ((path, point) <- List("/up-other" -> declares(), "/up" -> om(), "/up" -> null)) {
          arrivals.clear()
          val cx = ctx(client("auth" -> null), point)
          rep.eqI("redirect.elsewhere " + path, 200, status(cx.utility.fetcher(cx, apibase + path,
            om("method" -> "GET", "headers" -> apiHeaders()))))
          val landed = at("other")
          rep.eqI("redirect.elsewhere.sent " + path, 1, landed.size)
          if (landed.nonEmpty) {
            for (name <- List("authorization", "x-api-key", "cookie")) {
              rep.check("redirect.elsewhere " + path + " " + name, landed.head.headers.get(name) == null,
                path + ": " + name + " was sent")
            }
            rep.eq("redirect.elsewhere.opt " + path, OPT, landed.head.headers.get("x-opt"))
          }
        }
      }
    }
    finally {
      api.stop(0)
      other.stop(0)
    }

    rep.finish("ORIGIN")
  }
}
