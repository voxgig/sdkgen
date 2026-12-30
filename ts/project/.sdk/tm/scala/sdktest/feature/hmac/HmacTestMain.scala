// The scala port of tm/ts/test/feature/hmac/Hmac.test.ts. Every scala SDK
// carries the hmac feature, so a test whose subject the SDK lacks prints why
// it is skipped.

import java.io.ByteArrayInputStream
import java.lang.reflect.{Method, Modifier}
import java.net.{InetSocketAddress, URI, URLEncoder}
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.{ArrayList, Base64, LinkedHashMap, List => JList, Map => JMap}
import java.util.function.{BiFunction, Consumer, Supplier}
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

import com.sun.net.httpserver.{HttpExchange, HttpServer}

import SCALAPACKAGE.core._
import SCALAPACKAGE.feature._
import SCALAPACKAGE.utility.{Fetcher, OptionUtility}
import SCALAPACKAGE.utility.struct.Struct

object HmacTestMain {

  final case class Sent(url: String, method: String, headers: JMap[String, Object], body: Object)

  final case class Target(accessor: Method, op: String, matched: JMap[String, Object])

  final class Skip(why: String) extends RuntimeException(why)

  // The vendor's published example request, and the same request as a POST.
  private val APIKEY = "api_0c169931aa624727a6d7202ab1e9d320"
  private val SECRET = "6bf6b48e1794489598bbef89aab69948"
  private val NONCE = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67"
  private val NOW: java.lang.Long = java.lang.Long.valueOf(1664932648L)
  private val BASE = "https://api.payconex.net"
  private val PATH = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1"
  private val HEADER = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " +
    "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " +
    "timestamp=\"1664932648\", " +
    "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\""

  private val POSTED_BODY = "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}"
  private val POSTED_HEADER = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " +
    "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " +
    "timestamp=\"1664932648\", " +
    "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\""

  // The vendor's format as the generator compiles it.
  private val VENDOR_FORMAT: Object = jmap(
    "header" -> "authorization",
    "value" -> jlist("Hmac id=\"", "id", "\", nonce=\"", "nonce", "\", timestamp=\"", "timestamp",
      "\", response=\"", "signature", "\""),
    "sign" -> jlist("", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", ""),
    "digest" -> "sha256", "decode" -> "utf8", "output" -> "hex",
    "body" -> jmap("digest" -> "sha256", "output" -> "hex"),
    "nonce" -> jmap("bytes" -> java.lang.Integer.valueOf(32), "output" -> "hex"),
    "time" -> "unix", "path" -> "path",
  )

  private val RFC4231_KEY = "Jefe"
  private val RFC4231_DATA = "what do ya want for nothing?"
  private val RFC4231_2 = List(
    "sha256" -> "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
    "sha512" -> ("164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99" +
      "4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737"),
  )

  private def jmap(kv: (String, Object)*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    kv.foreach { case (k, v) => m.put(k, v) }
    m
  }

  private def jlist(vs: Object*): JList[Object] = new ArrayList[Object](java.util.Arrays.asList(vs*))

  private def asMap(v: Object): JMap[String, Object] = v match {
    case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
    case _ => null
  }

  private def asList(v: Object): List[Object] = v match {
    case l: JList[_] => l.toArray.toList
    case _ => Nil
  }

  private lazy val CONFIG: JMap[String, Object] = SCALAPACKAGE.core.Config.sharedConfig()

  private lazy val SCHEME: JMap[String, Object] =
    asList(CONFIG.get("schemes")).map(asMap).find(s => s != null && "hmac" == s.get("kind")).orNull

  private lazy val FORMAT: JMap[String, Object] =
    Option(if (SCHEME == null) null else asMap(SCHEME.get("hmac"))).getOrElse(new LinkedHashMap())

  private lazy val SIGNHEADER: String = FORMAT.get("header") match {
    case s: String => s
    case _ => "authorization"
  }

  // Numbers parse from the config as whichever type the JSON reader picks.
  private def plain(v: Object): Object = v match {
    case n: Number => java.lang.Long.valueOf(n.longValue())
    case m: JMap[_, _] =>
      val out = new LinkedHashMap[String, Object]()
      m.asInstanceOf[JMap[Object, Object]].forEach((k, x) => out.put(String.valueOf(k), plain(x)))
      out
    case l: JList[_] => jlist(l.toArray.toList.map(plain)*)
    case other => other
  }

  private lazy val VENDOR: Boolean = SCHEME != null && plain(FORMAT) == plain(VENDOR_FORMAT)

  private lazy val HASHES: Boolean =
    (asList(FORMAT.get("sign")) ++ asList(FORMAT.get("value"))).contains("bodyhash")

  // Whether the project requires the credential of the set the scheme is sent alone in.
  private lazy val REQUIRED: Boolean = SCHEME != null && SdkTestSupport.sets().find(set =>
    OptionUtility.setSchemes(set) match {
      case List(one) => SCHEME.get("name") == one.get("name")
      case _ => false
    }).exists(set => asList(set.get("credential")).nonEmpty)

  private def hasFeature(name: String): Boolean = {
    val f = asMap(CONFIG.get("feature"))
    f != null && f.get(name) != null
  }

  private def hex(bytes: Array[Byte]): String = bytes.map(b => "%02x".format(b & 0xff)).mkString

  private def assume(cond: Boolean, why: String): Unit = if (!cond) throw new Skip(why)

  private def scheme(): Unit = assume(SCHEME != null, "this SDK's API declares no hmac scheme")

  private def vendor(): Unit = {
    scheme()
    assume(VENDOR, "this SDK's hmac scheme does not sign as the vendor example does")
  }

  private def need(name: String): Unit =
    assume(hasFeature(name), "this SDK was generated without the " + name + " feature")

  private def check(cond: Boolean, msg: => String): Unit = if (!cond) throw new AssertionError(msg)

  private def same(exp: Any, act: Any, what: String = ""): Unit =
    check(exp == act, what + " expected <" + exp + ">, got <" + act + ">")

  private def hmacOn(): JMap[String, Object] = jmap("hmac" -> jmap("active" -> java.lang.Boolean.TRUE))

  private def named(name: String, kv: (String, Object)*): JMap[String, Object] =
    jmap((Seq("name" -> name, "active" -> java.lang.Boolean.TRUE) ++ kv)*)

  // A client of the hmac scheme, in test mode unless told otherwise, whose
  // transport records what it is sent and answers with the statuses given.
  private def client(
    feature: Object = null,
    statuses: List[Int] = List(200),
    seam: Seq[(String, Object)] = Seq("now" -> NOW, "nonce" -> NONCE),
    test: Boolean = true,
    apikey: String = APIKEY,
    secret: String = SECRET,
  ): (ProjectNameSDK, ArrayList[Sent]) = {
    val sent = new ArrayList[Sent]()
    val fetch: BiFunction[String, JMap[String, Object], Object] =
      (url: String, fetchdef: JMap[String, Object]) => sent.synchronized {
        val headers = Option(asMap(fetchdef.get("headers"))).getOrElse(new LinkedHashMap[String, Object]())
        sent.add(Sent(url, String.valueOf(fetchdef.get("method")), new LinkedHashMap[String, Object](headers),
          fetchdef.get("body")))
        val status = statuses(math.min(sent.size, statuses.size) - 1)
        val json: Supplier[Object] = () => jmap("id" -> "i1")
        jmap(
          "status" -> java.lang.Integer.valueOf(status),
          "statusText" -> (if (status < 400) "OK" else "ERR"),
          "headers" -> jmap("content-type" -> "application/json"),
          "json" -> json,
        )
      }
    val system = jmap((Seq("fetch" -> fetch) ++ seam)*)
    val opts = SdkTestSupport.credential(apikey, secret, SCHEME)
    opts.putAll(jmap(
      "test" -> jmap("active" -> java.lang.Boolean.valueOf(test)),
      "base" -> BASE, "path" -> jmap("prefix" -> "", "suffix" -> ""),
      "auth" -> jmap("scheme" -> (if (SCHEME == null) null else SCHEME.get("name"))),
      "system" -> system,
      "feature" -> unmocked(if (feature == null) hmacOn() else feature),
    ))
    val sdk = new ProjectNameSDK(SdkTestSupport.atPath(opts))
    (sdk, sent)
  }

  // Test mode answers from the mock unless the test feature is switched off,
  // as these clients' own transport must answer.
  private def unmocked(feature: Object): Object =
    if (!hasFeature("test")) feature
    else feature match {
      case list: JList[_] =>
        val out = new ArrayList[Object](list.asInstanceOf[JList[Object]])
        out.add(named("test", "active" -> java.lang.Boolean.FALSE))
        out
      case _ =>
        val out = jmap("test" -> jmap("active" -> java.lang.Boolean.FALSE))
        val set = asMap(feature)
        if (set != null) out.putAll(set)
        out
    }

  private def hmacOf(sdk: ProjectNameSDK): HmacFeature =
    sdk.features.toArray.collectFirst { case f: HmacFeature => f }.get

  private def counts(sdk: ProjectNameSDK): (Int, Int) = {
    val h = hmacOf(sdk)
    (h.signed, h.refused)
  }

  private def direct(sdk: ProjectNameSDK, method: String, body: Object = null): JMap[String, Object] = {
    val args = jmap("method" -> method, "path" -> PATH)
    if (body != null) args.put("body", body)
    sdk.direct(args)
  }

  private def sig(req: Sent): Object = req.headers.get(SIGNHEADER)

  // The client signing with the format given in place of its API's.
  private def signingAs(sdk: ProjectNameSDK, format: Object): ProjectNameSDK = {
    hmacOf(sdk).format = asMap(format)
    sdk
  }

  // The vendor's format, with the entries given in place of its own.
  private def vendorWith(kv: (String, Object)*): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object](asMap(VENDOR_FORMAT))
    kv.foreach { case (k, v) => out.put(k, v) }
    out
  }

  // A local server recording each request, and a live client of it signing in
  // the vendor's format.
  private def serving[T](answer: HttpExchange => Unit)(body: (ProjectNameSDK, ArrayList[Sent]) => T): T =
    listening(answer)((base, seen) => body(live(base), seen))

  // A local server recording each request, answering through the handler given.
  private def listening[T](answer: HttpExchange => Unit)(body: (String, ArrayList[Sent]) => T): T = {
    val seen = new ArrayList[Sent]()
    val http = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0)
    val base = "http://127.0.0.1:" + http.getAddress.getPort
    http.createContext("/", (ex: HttpExchange) => {
      val headers = new LinkedHashMap[String, Object]()
      ex.getRequestHeaders.keySet().forEach(name =>
        headers.put(name.toLowerCase(java.util.Locale.ROOT), ex.getRequestHeaders.getFirst(name)))
      seen.synchronized {
        seen.add(Sent(base + ex.getRequestURI, ex.getRequestMethod, headers,
          new String(ex.getRequestBody.readAllBytes(), StandardCharsets.UTF_8)))
      }
      answer(ex)
      ex.close()
    })
    http.start()
    try body(base, seen)
    finally http.stop(0)
  }

  private def live(base: String): ProjectNameSDK = {
    val opts = SdkTestSupport.credential(APIKEY, SECRET, SCHEME)
    opts.putAll(jmap(
      "test" -> jmap("active" -> java.lang.Boolean.FALSE),
      "base" -> base, "path" -> jmap("prefix" -> "", "suffix" -> ""),
      "auth" -> jmap("scheme" -> SCHEME.get("name")),
      "feature" -> hmacOn(),
    ))
    signingAs(new ProjectNameSDK(SdkTestSupport.atPath(opts)), VENDOR_FORMAT)
  }

  private def answerOk(ex: HttpExchange): Unit = {
    val out = "{\"id\":\"i1\"}".getBytes(StandardCharsets.UTF_8)
    ex.getResponseHeaders.set("content-type", "application/json")
    ex.sendResponseHeaders(200, out.length.toLong)
    val stream = ex.getResponseBody
    try stream.write(out) finally stream.close()
  }

  // What javax.crypto signs for a request the transport received, in the vendor's format.
  private def verify(req: Sent, secret: String = SECRET): String = {
    val m = "nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\"".r
      .findFirstMatchIn(String.valueOf(req.headers.get("authorization"))).get
    val body = (req.body match { case s: String => s; case _ => "" }).getBytes(StandardCharsets.UTF_8)
    val bodyhash = hex(MessageDigest.getInstance("SHA-256").digest(body))
    val signed = req.method + " " + new URI(req.url).getRawPath + "\n" + m.group(1) + "\n" + m.group(2) +
      "\n\n" + bodyhash
    val mac = Mac.getInstance("HmacSHA256")
    mac.init(new SecretKeySpec(secret.getBytes(StandardCharsets.UTF_8), "HmacSHA256"))
    same(hex(mac.doFinal(signed.getBytes(StandardCharsets.UTF_8))), m.group(3), "signature")
    m.group(1)
  }

  private def accessors(): List[Method] =
    classOf[ProjectNameSDK].getMethods.toList
      .filter(m => classOf[SdkEntity].isAssignableFrom(m.getReturnType) &&
        1 == m.getParameterCount && Modifier.isPublic(m.getModifiers))
      .sortBy(_.getName)

  private def entityOf(sdk: ProjectNameSDK, m: Method): SdkEntity =
    try m.invoke(sdk, Seq[Object](null)*) match {
      case e: SdkEntity => e
      case _ => null
    } catch { case _: Throwable => null }

  private def call(sdk: ProjectNameSDK, target: Target): Object = {
    val ent = entityOf(sdk, target.accessor)
    val arg = new LinkedHashMap[String, Object](target.matched)
    target.op match {
      case "list" => ent.list(arg, null)
      case "load" => ent.load(arg, null)
      case "create" => ent.create(arg, null)
      case "update" => ent.update(arg, null)
      case "patch" => ent.patch(arg, null)
      case "remove" => ent.remove(arg, null)
      case op => throw new IllegalArgumentException("no such op: " + op)
    }
  }

  private val OPS = List("create", "list", "load", "patch", "remove", "update")

  // The first operation, of those named, that completes against a plain 200:
  // with no arguments, else with every path parameter its points declare. Where
  // none does, an error not the SDK's own, or nothing tried, fails the search.
  private def usableOp(only: List[String] = OPS): Target = {
    val failures = scala.collection.mutable.ListBuffer[Throwable]()
    val entities = Option(asMap(CONFIG.get("entity"))).getOrElse(new LinkedHashMap[String, Object]())
    for (m <- accessors()) {
      val inst = entityOf(client(feature = new LinkedHashMap[String, Object]())._1, m)
      val opdefs = if (inst == null) null else asMap(Struct.getprop(entities.get(inst.getName()), "op"))
      if (opdefs != null) {
        for (op <- only.filter(o => opdefs.get(o) != null)) {
          val filled = new LinkedHashMap[String, Object]()
          for (point <- asList(Struct.getprop(opdefs.get(op), "points"))) {
            for (p <- asList(Struct.getpath(point, java.util.List.of("args", "params")))) {
              Struct.getprop(p, "name") match {
                case name: String => filled.put(name, "p1")
                case _ =>
              }
            }
          }
          for (matched <- List(new LinkedHashMap[String, Object](), filled)) {
            val target = Target(m, op, matched)
            val ok = try { call(client(feature = new LinkedHashMap[String, Object]())._1, target); true }
              catch { case e: Throwable => failures += e; false }
            if (ok) return target
          }
        }
      }
    }
    failures.find(e => !e.isInstanceOf[SdkError]).foreach(e => throw e)
    val declared = entities.values().toArray.exists(ent =>
      only.exists(op => Struct.getprop(Struct.getprop(ent, "op"), op) != null))
    check(failures.nonEmpty || !declared, "the search tried none of the operations this SDK declares")
    null
  }

  private def okOf(res: JMap[String, Object]): Unit =
    check(java.lang.Boolean.TRUE == res.get("ok"), String.valueOf(res.get("err")))

  def aGetIsSignedAsTheVendorExampleIs(): Unit = {
    vendor()
    val (sdk, sent) = client()
    okOf(direct(sdk, "GET"))
    same(HEADER, sent.get(0).headers.get("authorization"))
    same((1, 0), counts(sdk))
  }

  def aPostHashesItsBodyExactlyAsSent(): Unit = {
    vendor()
    val (sdk, sent) = client()
    okOf(direct(sdk, "POST", POSTED_BODY))
    same(POSTED_BODY, sent.get(0).body)
    same(POSTED_HEADER, sent.get(0).headers.get("authorization"))

    for (body <- List[Object](Int.box(42), Double.box(2.5), Boolean.box(true), Boolean.box(false))) {
      val (sdk, sent) = client()
      okOf(direct(sdk, "POST", body))
      same(body.toString, sent.get(0).body)
      verify(sent.get(0))
    }
  }

  def theSigningPrimitiveMeetsRfc4231TestCase2(): Unit =
    for ((digest, expected) <- RFC4231_2) {
      same(expected, hex(HmacFeature.hmac(digest, RFC4231_KEY.getBytes(StandardCharsets.UTF_8),
        RFC4231_DATA.getBytes(StandardCharsets.UTF_8))), digest)
    }

  def aRedirectOnTheSameOriginIsSignedAfreshForItsOwnPath(): Unit = {
    scheme()
    serving { ex =>
      if ("/first" == ex.getRequestURI.getPath) {
        ex.getResponseHeaders.set("location", "/second")
        ex.sendResponseHeaders(307, -1)
      }
      else answerOk(ex)
    } { (sdk, seen) =>
      okOf(sdk.direct(jmap("method" -> "GET", "path" -> "/first")))
      same(List("/first", "/second"), seen.toArray.toList.map { case s: Sent => new URI(s.url).getPath })
      check(verify(seen.get(0)) != verify(seen.get(1)), "one nonce per request")
      same((2, 0), counts(sdk))
    }
  }

  def aRedirectChainThatHasLeftItsFirstOriginIsNeverSignedAgain(): Unit = {
    scheme()
    val trail = new ArrayList[String]()
    var back = ""
    listening { ex =>
      trail.synchronized(trail.add("away " + ex.getRequestURI.getPath))
      ex.getResponseHeaders.set("location", if ("/second" == ex.getRequestURI.getPath) "/third" else back)
      ex.sendResponseHeaders(307, -1)
    } { (there, away) =>
      listening { ex =>
        trail.synchronized(trail.add("home " + ex.getRequestURI.getPath))
        if ("/first" == ex.getRequestURI.getPath) {
          ex.getResponseHeaders.set("location", there + "/second")
          ex.sendResponseHeaders(307, -1)
        }
        else answerOk(ex)
      } { (here, home) =>
        back = here + "/fourth"
        val sdk = live(here)
        okOf(sdk.direct(jmap("method" -> "GET", "path" -> "/first")))
        same(List("home /first", "away /second", "away /third", "home /fourth"), trail.toArray.toList)
        verify(home.get(0))
        for (req <- List(away.get(0), away.get(1), home.get(1)))
          check(!req.headers.containsKey("authorization"), req.url + " carries a signature")
        same((1, 0), counts(sdk))
      }
    }
  }

  // java.net.http adds no Content-Type of its own, so an untyped body is
  // signed and sent untyped.
  def anUntypedBodyIsSignedWithTheTypeItIsSentWith(): Unit = {
    scheme()
    serving(answerOk) { (sdk, seen) =>
      signingAs(sdk, vendorWith("sign" ->
        jlist("", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n", "timestamp", "")))
      // The request reaches the signer untyped, whatever this SDK's default headers say.
      val utility = sdk.getRootCtx().utility
      val signing: FetcherFn = utility.fetcher
      utility.fetcher = (ctx, url, fetchdef) => {
        val headers = new LinkedHashMap[String, Object](asMap(fetchdef.get("headers")))
        headers.keySet().removeIf(k => "content-type".equalsIgnoreCase(k))
        val fdef = new LinkedHashMap[String, Object](fetchdef)
        fdef.put("headers", headers)
        signing(ctx, url, fdef)
      }
      okOf(sdk.direct(jmap("method" -> "POST", "path" -> PATH, "body" -> POSTED_BODY)))
      same(POSTED_BODY, seen.get(0).body)
      same(null, seen.get(0).headers.get("content-type"))
      val m = "nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\"".r
        .findFirstMatchIn(String.valueOf(seen.get(0).headers.get("authorization"))).get
      val signed = "POST " + PATH + "\n" + "" + "\n" + m.group(1) + "\n" + m.group(2)
      same(hex(HmacFeature.hmac("sha256", SECRET.getBytes(StandardCharsets.UTF_8),
        signed.getBytes(StandardCharsets.UTF_8))), m.group(3), "signature")
    }
  }

  def aHexKeySignsAsTheBytesItSpells(): Unit = {
    scheme()
    val headers = for ((secret, decode) <- List(RFC4231_KEY -> "utf8", "4a656665" -> "hex")) yield {
      val (sdk, sent) = client(secret = secret)
      signingAs(sdk, vendorWith("decode" -> decode))
      okOf(direct(sdk, "GET"))
      same((1, 0), counts(sdk), decode)
      verify(sent.get(0), RFC4231_KEY)
      sent.get(0).headers.get("authorization")
    }
    same(headers(0), headers(1))
  }

  def aRetryIsSignedAfreshWhereverHmacIsActivated(): Unit = {
    scheme()
    need("retry")
    val retry = named("retry", "delay" -> jmap("min" -> java.lang.Integer.valueOf(1)), "jitter" -> java.lang.Boolean.FALSE)
    val hmac = named("hmac")
    for (feature <- List(jlist(hmac, retry), jlist(retry, hmac))) {
      val (sdk, sent) = client(feature = feature, statuses = List(503, 200), seam = Seq("now" -> NOW))
      okOf(direct(sdk, "GET"))
      same(2, sent.size)
      check(sig(sent.get(0)) != sig(sent.get(1)), "one signature per attempt")
      if (VENDOR) check(verify(sent.get(0)) != verify(sent.get(1)), "one nonce per attempt")
      same((2, 0), counts(sdk))
    }
  }

  def aRetriedWriteKeepsItsIdempotencyKeyAndIsSignedAfresh(): Unit = {
    scheme()
    need("retry")
    need("idempotency")
    val write = usableOp(List("create", "update", "remove"))
    assume(write != null, "no write of this SDK completes against a plain 200")
    val (sdk, sent) = client(statuses = List(503, 200), seam = Seq("now" -> NOW), feature = jlist(
      named("idempotency"),
      named("retry", "delay" -> jmap("min" -> java.lang.Integer.valueOf(1)), "jitter" -> java.lang.Boolean.FALSE),
      named("hmac"),
    ))
    call(sdk, write)
    same(2, sent.size)
    val key = sent.get(0).headers.get("Idempotency-Key")
    check(key.isInstanceOf[String] && key == sent.get(1).headers.get("Idempotency-Key"), "one key for both")
    check(sig(sent.get(0)) != sig(sent.get(1)), "one signature per attempt")
  }

  def aResponseServedFromTheCacheIsNeverSigned(): Unit = {
    scheme()
    need("cache")
    val (sdk, sent) = client(feature = jlist(named("cache", "ttl" -> java.lang.Integer.valueOf(10000)),
      named("hmac")))
    direct(sdk, "GET")
    direct(sdk, "GET")
    same(1, sent.size)
    same((1, 0), counts(sdk))
  }

  def aStreamBodyIsRefusedNamingItBeforeItIsSent(): Unit = {
    scheme()
    assume(HASHES, "this SDK's hmac scheme does not hash the body")
    val (sdk, sent) = client()
    val res = direct(sdk, "POST", new ByteArrayInputStream(Array[Byte](1, 2, 3)))
    same(java.lang.Boolean.FALSE, res.get("ok"))
    val err = res.get("err").asInstanceOf[SdkError]
    same("hmac_body", err.code)
    check(err.getMessage.contains("a stream body"), err.getMessage)
    same(0, sent.size)
    same((0, 1), counts(sdk))
  }

  def theTimeAndNonceOptionsAreReadInTestModeOnly(): Unit = {
    scheme()
    val first = client()
    val second = client()
    direct(first._1, "GET")
    direct(second._1, "GET")
    same(sig(first._2.get(0)), sig(second._2.get(0)))

    val live = client(test = false)
    direct(live._1, "GET")
    check(sig(first._2.get(0)) != sig(live._2.get(0)), "a live signature is not the seam's")
    check(!String.valueOf(sig(live._2.get(0))).contains(NONCE), "a live nonce is not the seam's")
  }

  def aTestClientWithoutItsCredentialsIsSentUnsigned(): Unit = {
    scheme()
    val (sdk, sent) = client(apikey = "", secret = "")
    okOf(direct(sdk, "GET"))
    same(null, sig(sent.get(0)))
    same((0, 0), counts(sdk))
  }

  // Switched off by name: an empty map keeps a model default that turns it on.
  // Where the project requires the credential the client is refused; else it
  // sends the request unsigned, and the refusal names the feature.
  def aLiveClientOfTheSchemeWithoutTheFeatureIsRefusedOnlyWhereItsCredentialIsRequired(): Unit = {
    scheme()
    val off = jmap("hmac" -> jmap("active" -> java.lang.Boolean.FALSE))
    if (REQUIRED) {
      val err = try { client(test = false, feature = off); null }
        catch { case e: SdkError => e }
      check(err != null, "the client was constructed")
      check("hmac_inactive|signs every request".r.findFirstIn(err.code + " " + err.getMessage).isDefined,
        err.getMessage)
      return
    }
    val (sdk, sent) = client(test = false, feature = off, statuses = List(401))
    val utility = sdk.getUtility()
    val point = jmap("parts" -> new ArrayList[Object](), "args" -> jmap("params" -> new ArrayList[Object]()),
      "params" -> new ArrayList[Object](), "alias" -> jmap(), "transform" -> jmap())
    val ctx = utility.makeContext(jmap("opname" -> "list", "point" -> point), sdk.getRootCtx())
    utility.makeSpec(ctx)
    utility.makeRequest(ctx)
    utility.makeResponse(ctx)
    same(1, sent.size, "requests sent")
    same(null, sig(sent.get(0)), "signature")
    same(401, ctx.result.status, "status")
    val said = ctx.result.err match {
      case e: SdkError => e.msg
      case other => String.valueOf(other)
    }
    check(": the hmac feature is not active$".r.findFirstIn(said).isDefined, said)
    println("hmac: a client without the feature constructed and its 401 named the feature")
  }

  def neitherACredentialNorASignatureReachesADiagnostic(): Unit = {
    scheme()
    val canary = List("CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4")
    val forms = canary.flatMap(v => List(v,
      Base64.getEncoder.encodeToString(v.getBytes(StandardCharsets.UTF_8)), URLEncoder.encode(v, "UTF-8")))
    val records = new ArrayList[Object]()
    val sink: Consumer[Object] = rec => records.synchronized { records.add(rec); () }
    val feature = hmacOn()
    if (hasFeature("log")) {
      feature.put("log", jmap("active" -> java.lang.Boolean.TRUE, "logger" ->
        jmap(List("trace", "debug", "info", "warn", "error", "fatal").map(l => l -> (sink: Object))*)))
    }
    if (hasFeature("debug")) {
      feature.put("debug", jmap("active" -> java.lang.Boolean.TRUE, "trace" -> java.lang.Boolean.TRUE,
        "sink" -> sink))
    }
    if (hasFeature("audit")) feature.put("audit", jmap("active" -> java.lang.Boolean.TRUE, "sink" -> sink))
    if (hasFeature("telemetry")) {
      feature.put("telemetry", jmap("active" -> java.lang.Boolean.TRUE, "exporter" -> sink))
    }

    // Each call is answered once with success and once with a failure.
    val op = usableOp()
    val (sdk, sent) = client(apikey = canary(0), secret = canary(1), feature = feature,
      statuses = List(200, 401, 200, 401))
    val results = new ArrayList[Object]()
    for (target <- if (op == null) Nil else List(op, op)) {
      results.add(try call(sdk, target) catch { case e: Throwable => e })
    }
    for (body <- List(null, POSTED_BODY)) {
      val res = direct(sdk, if (body == null) "GET" else "POST", body)
      results.add(res)
      results.add(res.get("err"))
    }
    println("hmac: swept " + (if (op == null) 0 else 2) + " operation call(s), 2 direct call(s)")

    check(!sent.isEmpty && sent.toArray.forall { case s: Sent => sig(s).isInstanceOf[String] },
      "every request is signed")
    if (op != null && 1 < feature.size) {
      check(!records.isEmpty, "the diagnostics recorded the calls they are swept for")
    }
    // The context an error carries stays out of every serialiser, so it is not read here.
    def text(v: Object): String = v match {
      case e: SdkError => e.toString + " " + e.toJson() + " " + stack(e)
      case e: Throwable => e.toString + " " + stack(e)
      case m: JMap[_, _] => String.valueOf(m) + " " + m.values().toArray.map(text).mkString(" ")
      case other => String.valueOf(other) + " " + (try Struct.jsonify(other) catch { case _: RuntimeException => "" })
    }
    val swept = (records.toArray.toList ++ results.toArray.toList :+ sdk).map(text).mkString("\n")
    for (value <- forms ++ sent.toArray.toList.map { case s: Sent => String.valueOf(sig(s)) }) {
      check(!swept.contains(value), "emitted: " + value)
    }
  }

  private def stack(e: Throwable): String = {
    val w = new java.io.StringWriter()
    e.printStackTrace(new java.io.PrintWriter(w))
    w.toString
  }

  // A request to another origin goes bare: neither it nor a hop of it is
  // signed, and the credential it states goes as stated.
  def aBareRequestIsNeverSignedNorIsAHopOfIt(): Unit = {
    scheme()
    listening { ex =>
      if ("/hop" == ex.getRequestURI.getPath) {
        ex.getResponseHeaders.set("location", "/landed")
        ex.sendResponseHeaders(302, -1)
      }
      else answerOk(ex)
    } { (there, away) =>
      serving(answerOk) { (sdk, home) =>
        val ctx = sdk.getUtility().makeContext(jmap("opname" -> "load"), sdk.getRootCtx())
        val res = Fetcher.bareRequest(ctx, there + "/hop", jmap("headers" -> jmap("Authorization" -> "Token STATED")))
        same(200, asMap(res).get("status"))
        same(2, away.size)
        for (req <- away.toArray.toList.map(_.asInstanceOf[Sent])) {
          same("Token STATED", req.headers.get("authorization"), req.url + " was signed")
        }
        same((0, 0), counts(sdk))

        okOf(sdk.direct(jmap("method" -> "GET", "path" -> "/own")))
        verify(home.get(0))
        same((1, 0), counts(sdk))
      }
    }
  }

  // A hop to a server the request's point declares stays on the API's
  // origins, so it is signed again.
  def aHopToAServerThePointDeclaresIsSignedAgain(): Unit = {
    scheme()
    listening(answerOk) { (there, away) =>
      listening { ex =>
        ex.getResponseHeaders.set("location", there + "/landed")
        ex.sendResponseHeaders(307, -1)
      } { (here, home) =>
        val sdk = live(here)
        val ctx = sdk.getUtility().makeContext(jmap("opname" -> "load",
          "point" -> jmap("servers" -> jlist(jmap("url" -> (there + "/api/2.0"))))), sdk.getRootCtx())
        val res = ctx.utility.fetcher(ctx, here + "/up",
          jmap("method" -> "GET", "headers" -> new LinkedHashMap[String, Object]()))
        same(200, asMap(res).get("status"))
        same(1, away.size)
        val first = verify(home.get(0))
        val again = verify(away.get(0))
        check(first != again, "the hop to a declared server kept the first signature")
        same((2, 0), counts(sdk))
      }
    }
  }

  // Once a chain leaves the API's origins no later hop is signed, one back on
  // the API included.
  def aHopAfterTheChainLeftTheApiIsNeverSigned(): Unit = {
    scheme()
    var homebase = ""
    listening { ex =>
      ex.getResponseHeaders.set("location", homebase + "/home")
      ex.sendResponseHeaders(307, -1)
    } { (there, away) =>
      listening { ex =>
        if ("/away-back" == ex.getRequestURI.getPath) {
          ex.getResponseHeaders.set("location", there.replace("127.0.0.1", "localhost") + "/back")
          ex.sendResponseHeaders(307, -1)
        }
        else answerOk(ex)
      } { (here, home) =>
        homebase = here
        val sdk = live(here)
        val ctx = sdk.getUtility().makeContext(jmap("opname" -> "load",
          "point" -> jmap("servers" -> jlist(jmap("url" -> (there + "/api/2.0"))))), sdk.getRootCtx())
        val res = ctx.utility.fetcher(ctx, here + "/away-back",
          jmap("method" -> "GET", "headers" -> new LinkedHashMap[String, Object]()))
        same(200, asMap(res).get("status"))
        same((1, 0), counts(sdk))
        val seen = List("home" -> home, "away" -> away).flatMap { case (name, server) =>
          server.toArray.toList.map(_.asInstanceOf[Sent]).map(req => name + " " + new URI(req.url).getPath +
            (if (req.headers.get("authorization") == null) " -" else " signed"))
        }
        same(List("home /away-back signed", "home /home -", "away /back -"), seen)
      }
    }
  }

  def main(args: Array[String]): Unit = {
    val cases: List[(String, () => Unit)] = List(
      "aGetIsSignedAsTheVendorExampleIs" -> (() => aGetIsSignedAsTheVendorExampleIs()),
      "aPostHashesItsBodyExactlyAsSent" -> (() => aPostHashesItsBodyExactlyAsSent()),
      "theSigningPrimitiveMeetsRfc4231TestCase2" -> (() => theSigningPrimitiveMeetsRfc4231TestCase2()),
      "aRedirectOnTheSameOriginIsSignedAfreshForItsOwnPath" ->
        (() => aRedirectOnTheSameOriginIsSignedAfreshForItsOwnPath()),
      "aRedirectChainThatHasLeftItsFirstOriginIsNeverSignedAgain" ->
        (() => aRedirectChainThatHasLeftItsFirstOriginIsNeverSignedAgain()),
      "aBareRequestIsNeverSignedNorIsAHopOfIt" -> (() => aBareRequestIsNeverSignedNorIsAHopOfIt()),
      "aHopToAServerThePointDeclaresIsSignedAgain" -> (() => aHopToAServerThePointDeclaresIsSignedAgain()),
      "aHopAfterTheChainLeftTheApiIsNeverSigned" -> (() => aHopAfterTheChainLeftTheApiIsNeverSigned()),
      "anUntypedBodyIsSignedWithTheTypeItIsSentWith" -> (() => anUntypedBodyIsSignedWithTheTypeItIsSentWith()),
      "aHexKeySignsAsTheBytesItSpells" -> (() => aHexKeySignsAsTheBytesItSpells()),
      "aRetryIsSignedAfreshWhereverHmacIsActivated" -> (() => aRetryIsSignedAfreshWhereverHmacIsActivated()),
      "aRetriedWriteKeepsItsIdempotencyKeyAndIsSignedAfresh" ->
        (() => aRetriedWriteKeepsItsIdempotencyKeyAndIsSignedAfresh()),
      "aResponseServedFromTheCacheIsNeverSigned" -> (() => aResponseServedFromTheCacheIsNeverSigned()),
      "aStreamBodyIsRefusedNamingItBeforeItIsSent" -> (() => aStreamBodyIsRefusedNamingItBeforeItIsSent()),
      "theTimeAndNonceOptionsAreReadInTestModeOnly" -> (() => theTimeAndNonceOptionsAreReadInTestModeOnly()),
      "aTestClientWithoutItsCredentialsIsSentUnsigned" ->
        (() => aTestClientWithoutItsCredentialsIsSentUnsigned()),
      "aLiveClientOfTheSchemeWithoutTheFeatureIsRefusedOnlyWhereItsCredentialIsRequired" ->
        (() => aLiveClientOfTheSchemeWithoutTheFeatureIsRefusedOnlyWhereItsCredentialIsRequired()),
      "neitherACredentialNorASignatureReachesADiagnostic" ->
        (() => neitherACredentialNorASignatureReachesADiagnostic()),
    )
    var passed = 0
    var skipped = 0
    val failures = new ArrayList[String]()
    for ((name, body) <- cases) {
      try { body(); passed += 1 }
      catch {
        case s: Skip => skipped += 1; println("SKIP " + name + ": " + s.getMessage)
        case e: Throwable => failures.add(name + ": " + e)
      }
    }
    println("hmac: passed " + passed + " of " + cases.size + ", skipped " + skipped +
      ", failed " + failures.size())
    failures.forEach(f => println("  FAIL " + f))
    if (!failures.isEmpty) System.exit(1)
  }
}
