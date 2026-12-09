// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.

import java.net.{URI, URLDecoder}
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.function.Supplier

import SCALAPACKAGE.core.{Config, Context, Helpers, ProjectNameSDK, SdkError}

object SdkConstructionTestMain {

  // A base of its own, so the client takes the first scheme, not a server's.
  private val BASE = "https://keyless.example.test"

  private def om(kv: (String, Object)*): JMap[String, Object] = SdkTestSupport.om(kv*)

  private def map(value: Object): JMap[String, Object] = Helpers.toMapAny(value)

  def main(args: Array[String]): Unit = {
    val config = Config.makeConfig()
    val options = Option(map(config.get("options"))).getOrElse(om())
    val scheme = config.get("schemes") match {
      case list: JList[_] if !list.isEmpty => map(list.get(0).asInstanceOf[Object])
      case _ => null
    }
    val credential = new ArrayList[String]()
    (if (scheme != null && scheme.get("credential").isInstanceOf[JList[_]]) scheme.get("credential")
     else config.get("credential")) match {
      case list: JList[_] => list.toArray.foreach(one => credential.add(String.valueOf(one)))
      case _ =>
    }
    val auth = Option(if (scheme == null) null else map(scheme.get("auth")))
      .orElse(Option(map(options.get("auth")))).getOrElse(om())

    if (scheme != null && "hmac" == scheme.get("kind")) {
      println("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    }
    if (List("apikey", "secret").exists(name => options.get(name) match {
      case value: String => value.nonEmpty
      case _ => false
    })) {
      println("keyless: skipped, this SDK's config sets a credential")
      return
    }

    val rep = new SdkTestReport()
    val urls = new ArrayList[String]()
    val sent = new ArrayList[JMap[String, String]]()
    val fetcher: (Context, String, JMap[String, Object]) => Object = (_, fullurl, fetchdef) => {
      val headers = new LinkedHashMap[String, String]()
      Option(map(fetchdef.get("headers"))).foreach(_.forEach((name, value) =>
        headers.put(name.toLowerCase(java.util.Locale.ROOT), String.valueOf(value))))
      urls.add(fullurl)
      sent.add(headers)
      om("status" -> Integer.valueOf(200), "ok" -> java.lang.Boolean.TRUE,
        "json" -> ((() => new LinkedHashMap[String, Object]()): Supplier[Object]))
    }
    def opts = om("base" -> BASE, "utility" -> om("fetcher" -> fetcher))

    if (!credential.isEmpty) {
      rep.scope("keyless.refused") {
        val err =
          try { new ProjectNameSDK(opts); null }
          catch { case e: SdkError => e }
        rep.check("keyless.refused", err != null, "a client without its credential was not refused")
        if (err != null) {
          rep.eq("keyless.refused.code", "auth_required", err.code)
          credential.forEach(name => rep.check("keyless.refused.names", err.msg.contains(name), name + ": " + err.msg))
          rep.check("keyless.refused.escape", err.msg.contains("options.put(\"auth\", null)"), err.msg)
        }
        rep.eqI("keyless.refused.sent", 0, sent.size())
      }
      if (rep.failures.isEmpty) println("keyless: refused without " + String.join(", ", credential))
      rep.finish("CONSTRUCTION")
      return
    }

    rep.scope("keyless.sent") {
      val res = new ProjectNameSDK(opts).direct(om("path" -> "/keyless", "method" -> "GET"))
      rep.check("keyless.ok", java.lang.Boolean.TRUE == res.get("ok"), "the request failed: " + res.get("err"))
      rep.eqI("keyless.requests", 1, sent.size())
      if (1 == sent.size()) {
        val headers = sent.get(0)
        val seen = urls.get(0) + " " + headers
        val name = auth.get("name") match { case s: String => s; case _ => "" }
        val place = auth.get("in") match { case s: String => s; case _ => "" }
        val absent = List("authorization", "cookie") ++
          (if (("" == place || "header" == place) && name.nonEmpty) List(name.toLowerCase(java.util.Locale.ROOT))
           else Nil)
        absent.foreach(header => rep.check("keyless.header", !headers.containsKey(header), header + " was sent: " + seen))
        val prefixed = "(?i)^(basic|bearer)\\b".r
        headers.values().forEach(value =>
          rep.check("keyless.prefixed", prefixed.findFirstIn(value).isEmpty, "a credential header was sent: " + seen))
        if ("query" == place && name.nonEmpty) {
          Option(URI.create(urls.get(0)).getRawQuery).getOrElse("").split("&").filter(_.nonEmpty).foreach { pair =>
            val key = URLDecoder.decode(pair.split("=", 2)(0), StandardCharsets.UTF_8)
            rep.check("keyless.query", name != key, "the credential parameter was sent: " + seen)
          }
        }
      }
    }
    if (rep.failures.isEmpty) println("keyless: sent 1 request, no credential")
    rep.finish("CONSTRUCTION")
  }
}
