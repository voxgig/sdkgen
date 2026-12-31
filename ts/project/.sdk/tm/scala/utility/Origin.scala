package SCALAPACKAGE.utility

import java.net.{URI, URISyntaxException}
import java.util.{Collections, LinkedHashMap, List => JList, Map => JMap, Objects}
import scala.util.matching.Regex
import SCALAPACKAGE.core.{Context, FetcherFn, SdkError}
import SCALAPACKAGE.utility.struct.Struct

// The API's origins, and the bare request sent to any other.
object Origin {

  private val DEFAULT_PORT = Map("http" -> 80, "https" -> 443, "ws" -> 80, "wss" -> 443, "ftp" -> 21)

  // As a URL's origin is written: the scheme and host in lower case, and the
  // port where it is not the scheme's own. A URL that does not parse, or is
  // relative, names none; one of a scheme without an origin names "null".
  def originOf(url: String): String = {
    if (url == null) return ""
    val uri =
      try new URI(url.trim)
      catch { case _: URISyntaxException => return "" }
    if (uri.getScheme == null) return ""
    val scheme = uri.getScheme.toLowerCase(java.util.Locale.ROOT)
    DEFAULT_PORT.get(scheme) match {
      case Some(own) if uri.getHost != null && uri.getHost.nonEmpty =>
        val port = uri.getPort
        scheme + "://" + uri.getHost.toLowerCase(java.util.Locale.ROOT) +
          (if (port < 0 || port == own) "" else ":" + port)
      case _ => "null"
    }
  }

  // The origins a link declares for itself; the model's bn.link.origins.
  def linkOrigins(link: Object): JList[Object] = Struct.getprop(link, "origins", null) match {
    case l: JList[_] => l.asInstanceOf[JList[Object]]
    case _ => Collections.emptyList[Object]()
  }

  private val SERVER_VARIABLE = "\\{([^{}]+)\\}".r
  // A variable that opens the URL stands for its origin, as apidef reads it.
  private val ORIGIN_VARIABLE = "^\\{[^{}]+\\}($|[/?#])".r
  private val NETWORK = "(?i)^([a-z][a-z0-9+.-]*:)?//".r
  private val SCHEME = "(?i)^[a-z][a-z0-9+.-]*:".r

  private def text(value: Object): String = value match {
    case s: String => s
    case _ => ""
  }

  private def own(map: Object, name: String): String = map match {
    case m: JMap[_, _] => text(m.asInstanceOf[JMap[String, Object]].get(name))
    case _ => ""
  }

  // A server's URL as the client reaches it, and the variables left without a value.
  final case class ServerUrl(url: String, missing: List[String])

  // A point's server as the client reaches it: each variable at the caller's
  // value by its name, else its default, else, in test mode, a stand-in.
  def serverUrl(ctx: Context, server: Object): ServerUrl = {
    val values = Struct.getprop(OptionUtility.option(ctx, OptionUtility.DERIVED.server), "variable", null)
    val testmode = java.lang.Boolean.TRUE == OptionUtility.option(ctx, OptionUtility.DERIVED.testmode)
    val missing = scala.collection.mutable.ListBuffer[String]()
    val template = text(Struct.getprop(server, "template", null))
    val declared = if (template.nonEmpty) template else text(Struct.getprop(server, "url", null))
    var url = SERVER_VARIABLE.replaceAllIn(declared, (found: Regex.Match) => {
      val name = found.group(1)
      var value = own(values, name)
      if (value.isEmpty) value = own(Struct.getprop(server, "variables", null), name)
      if (value.isEmpty && testmode) value = "test-" + name
      if (value.isEmpty) {
        missing += name
        value = found.matched
      }
      Regex.quoteReplacement(value)
    })
    if (missing.nonEmpty) return ServerUrl(url, missing.toList)
    if (ORIGIN_VARIABLE.findFirstIn(declared).isDefined && NETWORK.findFirstIn(url).isEmpty &&
        !url.startsWith("/")) {
      url = "https://" + url
    }
    val base = text(OptionUtility.option(ctx, OptionUtility.OPTION.get("base")))
    if (url.nonEmpty && SCHEME.findFirstIn(url).isEmpty && base.nonEmpty) url = resolve(base, url)
    ServerUrl(url, Nil)
  }

  // RFC 3986 resolution; java.net.URI drops the slash a base with an empty
  // path stands for.
  private def resolve(base: String, ref: String): String =
    try {
      var from = new URI(base)
      if (from.getRawAuthority != null && (from.getRawPath == null || from.getRawPath.isEmpty)) {
        from = new URI(base + "/")
      }
      Fetcher.resolveLocation(from, ref).toString
    }
    catch { case _: URISyntaxException | _: IllegalArgumentException => ref }

  // The API's origins: the client's base, a server the point declares, an
  // origin the link declares, and, without a base, a direct() call's URL. A
  // server with a variable left names none.
  def apiOrigin(ctx: Context, url: Object, link: Object = null): Boolean = {
    val origin = url match {
      case s: String => originOf(s)
      case _ => ""
    }
    if (origin.isEmpty || "null" == origin) return false
    val base = if (ctx == null) null else OptionUtility.option(ctx, OptionUtility.OPTION.get("base"))
    val servers = (if (ctx == null) null else Struct.getprop(ctx.point, "servers", null)) match {
      case l: JList[_] => l.toArray.toList.map(serverUrl(ctx, _)).filter(_.missing.isEmpty).map(_.url)
      case _ => Nil
    }
    val direct =
      if (text(base).nonEmpty || ctx == null || ctx.out == null) Nil
      else List(Struct.getprop(ctx.out.get("direct"), "path", null))
    (base :: servers ++ linkOrigins(link).toArray.toList ++ direct).exists {
      case s: String => !s.exists(c => c == '{' || c == '}') && origin == originOf(s)
      case _ => false
    }
  }

  // A bare request's "bare" key holds its URL, method and headers as built,
  // and bareRequest records the same on its call, so a wrapper that rebuilds
  // the definition does not lose it. No wrapper signs it or adds to it, and it
  // is refused unless all three still read as built.
  def markBare(url: String, fetchdef: JMap[String, Object]): JMap[String, Object] = {
    val headers = headerRecord(fetchdef.get("headers"))
    val record = new LinkedHashMap[String, Object]()
    record.put("url", url)
    record.put("method", methodOf(fetchdef))
    record.put("headers", Collections.unmodifiableMap[String, Object](
      if (headers == null) new LinkedHashMap[String, Object]() else headers))
    fetchdef.put("bare", Collections.unmodifiableMap[String, Object](record))
    fetchdef
  }

  def isBare(fetchdef: Object): Boolean = fetchdef match {
    case m: JMap[_, _] => m.get("bare").isInstanceOf[JMap[_, _]]
    case _ => false
  }

  // The client's own tls trust judges the API's origins, and where a request
  // that is not bare began, as its credentials went there.
  def trustHolds(ctx: Context, url: String, first: String, fetchdef: Object): Boolean =
    (!isBare(fetchdef) && originOf(first) == originOf(url)) || apiOrigin(ctx, url)

  // The record of a bare request: its definition's, else its call's for the URL.
  // While a call has one on its way, a request to neither its URL nor one of
  // the API's origins is that request with its URL changed.
  def bareOf(ctx: Context, url: String, fetchdef: Object): JMap[String, Object] = {
    if (isBare(fetchdef)) {
      return fetchdef.asInstanceOf[JMap[String, Object]].get("bare").asInstanceOf[JMap[String, Object]]
    }
    val calls = (if (ctx == null || ctx.out == null) null else ctx.out.get("bare")) match {
      case held: JList[_] => held.toArray.map(_.asInstanceOf[JMap[String, Object]])
      case _ => Array[JMap[String, Object]]()
    }
    if (calls.isEmpty) null
    else calls.find(record => Objects.equals(url, record.get("url")))
      .getOrElse(if (apiOrigin(ctx, url)) null else calls.last)
  }

  private def methodOf(fetchdef: JMap[String, Object]): String = (fetchdef.get("method") match {
    case m: String if m.nonEmpty => m
    case _ => "GET"
  }).toUpperCase(java.util.Locale.ROOT)

  // As the JDK transport reads headers, where ts reads them as fetch does: a
  // map, each name in lower case and the last of its spellings winning, a null
  // value left unsent, any other as the text that goes out. A container that is
  // not a map cannot be read.
  private[utility] def headerRecord(headers: Object): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    headers match {
      case null => out
      case m: JMap[_, _] =>
        val it = m.entrySet().iterator()
        while (it.hasNext) {
          val h = it.next()
          val name = String.valueOf(h.getKey).toLowerCase(java.util.Locale.ROOT)
          h.getValue match {
            case null => out.remove(name)
            case v: Object =>
              out.remove(name)
              out.put(name, Plain.headerText(name, v))
          }
        }
        out
      case _ => null
    }
  }

  def bareRefusal(ctx: Context, url: String, fetchdef: JMap[String, Object],
      built: JMap[String, Object]): SdkError = {
    val changed =
      if (!Objects.equals(url, built.get("url"))) "URL"
      else if (!Objects.equals(methodOf(fetchdef), built.get("method"))) "method"
      else null
    if (changed != null) {
      return ctx.makeError("binary_link_refused",
        "a request to another origin had its " + changed + " changed after it was built")
    }
    val was = built.get("headers").asInstanceOf[JMap[String, Object]]
    val now = headerRecord(fetchdef.get("headers"))
    if (now == null) {
      return ctx.makeError("binary_link_refused", "a request to another origin carries headers that cannot be read")
    }
    val names = new java.util.TreeSet[String]()
    was.keySet().forEach(name => if (!Objects.equals(was.get(name), now.get(name))) names.add(name))
    now.keySet().forEach(name => if (!Objects.equals(was.get(name), now.get(name))) names.add(name))
    if (names.isEmpty) null
    else ctx.makeError("binary_link_refused",
      "a request to another origin had its headers changed after it was built: " + String.join(", ", names))
  }

  // A bare request as sent, with its own headers, else refused; any other
  // request as it is. The JDK client keeps no cookie or credential of its
  // own, so there is nothing further to leave out.
  def bareChecked(ctx: Context, url: String, fetchdef: JMap[String, Object]): JMap[String, Object] = {
    val bare = bareOf(ctx, url, fetchdef)
    if (bare == null) return fetchdef
    val refused = bareRefusal(ctx, url, fetchdef, bare)
    if (refused != null) throw refused
    val checked = new LinkedHashMap[String, Object](fetchdef)
    checked.put("headers", new LinkedHashMap[String, Object](bare.get("headers").asInstanceOf[JMap[String, Object]]))
    checked.put("bare", bare)
    checked
  }

  // The check in front of the transport the client installed: its own, the
  // test feature's mock or a caller's fetcher.
  def bareGuard(inner: FetcherFn): FetcherFn =
    (ctx, url, fetchdef) => inner(ctx, url, bareChecked(ctx, url, fetchdef))
}
