package SCALAPACKAGE.utility

import java.net.{URI, URISyntaxException}
import java.util.{Collections, LinkedHashMap, List => JList, Map => JMap, Objects}
import SCALAPACKAGE.core.{Context, SdkError}
import SCALAPACKAGE.utility.struct.Struct

// The API's origins, and the bare request sent to any other.
object Origin {

  private val DEFAULT_PORT = Map("http" -> 80, "https" -> 443, "ws" -> 80, "wss" -> 443, "ftp" -> 21)

  // As a URL's origin is written: the scheme and host in lower case, and the
  // port where it is not the scheme's own. A URL that does not parse, and one
  // of a scheme that has no origin, name none.
  def originOf(url: String): String = {
    if (url == null) return ""
    try {
      val uri = new URI(url.trim)
      val scheme = if (uri.getScheme == null) "" else uri.getScheme.toLowerCase(java.util.Locale.ROOT)
      DEFAULT_PORT.get(scheme) match {
        case Some(own) if uri.getHost != null =>
          val port = uri.getPort
          scheme + "://" + uri.getHost.toLowerCase(java.util.Locale.ROOT) +
            (if (port < 0 || port == own) "" else ":" + port)
        case _ => ""
      }
    }
    catch { case _: URISyntaxException => "" }
  }

  // The origins a link declares for itself; the model's bn.link.origins.
  def linkOrigins(link: Object): JList[Object] = Struct.getprop(link, "origins") match {
    case l: JList[_] => l.asInstanceOf[JList[Object]]
    case _ => Collections.emptyList[Object]()
  }

  // The API's origins: the client's base, a server the context's point
  // declares, and an origin the link declares, compared by exact origin. A URL
  // that does not parse, and a server still naming a variable, name none.
  def apiOrigin(ctx: Context, url: Object, link: Object = null): Boolean = {
    val origin = url match { case s: String => originOf(s); case _ => "" }
    if (origin.isEmpty) return false
    val base = if (ctx == null) null else OptionUtility.option(ctx, OptionUtility.OPTION.get("base"))
    val servers = (if (ctx == null) null else Struct.getprop(ctx.point, "servers")) match {
      case l: JList[_] => l.toArray.toList.map(server => Struct.getprop(server, "url"))
      case _ => Nil
    }
    (base :: servers ++ linkOrigins(link).toArray.toList).exists {
      case s: String => !s.exists(c => c == '{' || c == '}') && origin == originOf(s)
      case _ => false
    }
  }

  // A bare request is a fetch definition whose "bare" key holds its headers as
  // the transport reads them. No wrapper adds to it, signs it or answers its
  // refusal with a credential; the base transport refuses it unless its
  // headers still read the same, and sends that record.
  def markBare(fetchdef: JMap[String, Object]): JMap[String, Object] = {
    val record = headerRecord(fetchdef.get("headers"))
    fetchdef.put("bare", Collections.unmodifiableMap[String, Object](
      if (record == null) new LinkedHashMap[String, Object]() else record))
    fetchdef
  }

  def isBare(fetchdef: Object): Boolean = fetchdef match {
    case m: JMap[_, _] => m.get("bare").isInstanceOf[JMap[_, _]]
    case _ => false
  }

  // As the transport reads headers: a map, each name in lower case and the
  // last of its spellings winning, a null value left unsent. A value that is
  // not text, or a container that is not a map, cannot be read.
  private[utility] def headerRecord(headers: Object): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    headers match {
      case null => out
      case m: JMap[_, _] =>
        val it = m.entrySet().iterator()
        while (it.hasNext) {
          val h = it.next()
          h.getValue match {
            case null =>
            case v: String => out.put(String.valueOf(h.getKey).toLowerCase(java.util.Locale.ROOT), v)
            case _ => return null
          }
        }
        out
      case _ => null
    }
  }

  def bareRefusal(ctx: Context, fetchdef: JMap[String, Object]): SdkError = {
    val built = fetchdef.get("bare").asInstanceOf[JMap[String, Object]]
    val now = headerRecord(fetchdef.get("headers"))
    if (now == null) {
      return ctx.makeError("binary_link_refused", "a request to another origin carries headers that cannot be read")
    }
    val names = new java.util.TreeSet[String]()
    built.keySet().forEach(name => if (!Objects.equals(built.get(name), now.get(name))) names.add(name))
    now.keySet().forEach(name => if (!Objects.equals(built.get(name), now.get(name))) names.add(name))
    if (names.isEmpty) null
    else ctx.makeError("binary_link_refused",
      "a request to another origin had its headers changed after it was built: " + String.join(", ", names))
  }
}
