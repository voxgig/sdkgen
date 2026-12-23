package SCALAPACKAGE.feature

import java.io.InputStream
import java.net.URI
import java.nio.charset.StandardCharsets
import java.security.{MessageDigest, SecureRandom}
import java.time.{Instant, ZoneOffset}
import java.time.format.DateTimeFormatter
import java.util.{Base64, LinkedHashMap, List => JList, Map => JMap}
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

import SCALAPACKAGE.core.{Context, FetcherFn, SdkClient, SdkError}
import SCALAPACKAGE.utility.{CleanConfig, OptionUtility}
import SCALAPACKAGE.utility.OptionUtility.{DERIVED, OPTION, option}
import SCALAPACKAGE.utility.struct.Struct

// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.
class HmacFeature extends BaseFeature("hmac", "0.0.1", true) {

  private var client: SdkClient = null
  // Public, so a suite can sign as another format.
  var format: JMap[String, Object] = null

  // Activity tracking (mirrors the ts client._hmac record).
  private val lock = new Object()
  var signed: Int = 0
  var refused: Int = 0

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.active = FeatureOptions.foptBool(options, "active", false)
    if (!this.active) return

    this.format = HmacFeature.signingFormat(ctx)
    if (this.format == null) return

    // The signature's header is masked by its name, as a credential header is.
    val header = String.valueOf(this.format.get("header"))
    ctx.cleancfg match {
      case cfg: CleanConfig if !ctx.utility.cleanSecret(ctx, header, "") =>
        cfg.keys = cfg.keys :+ header.replace("-", "").replace("_", "")
      case _ =>
    }

    val inner: FetcherFn = ctx.utility.fetcher
    ctx.utility.fetcher = (ctx2, url, fetchdef) => inner(ctx2, url, sign(ctx2, url, fetchdef))

    // The base transport asks it to sign each redirect hop it follows itself.
    this.client.signer = (ctx2, url, fetchdef) => sign(ctx2, url, fetchdef)
  }

  private def sign(ctx: Context, url: String, fetchdef: JMap[String, Object]): JMap[String, Object] = {
    import HmacFeature._
    val fmt = this.format
    val testmode = java.lang.Boolean.TRUE == option(ctx, DERIVED.testmode)

    val scheme = OptionUtility.authScheme(ctx)
    val secret = str(OptionUtility.slotOption(ctx, scheme, "secret"))

    val held = this.held()
    val id = if (filled(held)) held else str(OptionUtility.slotOption(ctx, scheme, "id"))
    if ("" == id || "" == secret) {
      if (testmode) return fetchdef
      throw refuse(ctx, "hmac_credential", "the hmac scheme signs with the " + slotPath(scheme, "id") +
        " and " + slotPath(scheme, "secret") + " options, and " +
        slotPath(scheme, if ("" != id) "secret" else "id") + " is not set")
    }

    val key = keyBytes(secret, String.valueOf(fmt.get("decode")))
    if (key == null) {
      throw refuse(ctx, "hmac_secret", "the " + slotPath(scheme, "secret") + " option is not " + fmt.get("decode"))
    }

    val signParts = parts(fmt.get("sign"))
    val valueParts = parts(fmt.get("value"))
    val hashed = signParts.contains("bodyhash") || valueParts.contains("bodyhash")
    val body: Object = if (hashed) bodyBytes(ctx, fetchdef) else new Array[Byte](0)
    body match {
      case kind: String =>
        throw refuse(ctx, "hmac_body", "the hmac scheme hashes the body it signs, and a " +
          kind + " body cannot be hashed without buffering it")
      case _ =>
    }

    val seamNonce = if (testmode) option(ctx, OPTION.get("system.nonce")) else null
    val seamNow = if (testmode) option(ctx, OPTION.get("system.now")) else null
    val nonce = Maps.map(fmt.get("nonce"))
    val bodyFormat = Maps.map(fmt.get("body"))
    val at = new URI(url)
    val path = if (at.getRawPath == null) "" else at.getRawPath
    val query = if (at.getRawQuery == null) "" else at.getRawQuery
    val values = scala.collection.mutable.LinkedHashMap[String, String](
      "method" -> (fetchdef.get("method") match { case s: String => s; case _ => "GET" })
        .toUpperCase(java.util.Locale.ROOT),
      "path" -> (path + (if ("path+query" == fmt.get("path") && "" != query) "?" + query else "")),
      "query" -> query,
      "host" -> host(at),
      "contenttype" -> headerValue(fetchdef.get("headers"), "content-type"),
      "nonce" -> (seamNonce match {
        case s: String => s
        case _ => encode(random(nonce.get("bytes").asInstanceOf[Number].intValue()),
          String.valueOf(nonce.get("output")))
      }),
      "timestamp" -> stamp(seamNow match {
        case n: Number => (n.doubleValue() * 1000).toLong
        case _ => System.currentTimeMillis()
      }, String.valueOf(fmt.get("time"))),
      "bodyhash" -> (if (hashed) encode(digest(String.valueOf(bodyFormat.get("digest")),
        body.asInstanceOf[Array[Byte]]), String.valueOf(bodyFormat.get("output"))) else ""),
      "id" -> id,
    )
    values("signature") = encode(hmac(String.valueOf(fmt.get("digest")), key,
      fill(signParts, values).getBytes(StandardCharsets.UTF_8)), String.valueOf(fmt.get("output")))

    lock.synchronized {
      this.signed += 1
    }
    val out = new LinkedHashMap[String, Object](fetchdef)
    out.put("headers", withHeader(fetchdef.get("headers"), String.valueOf(fmt.get("header")),
      fill(valueParts, values)))
    out
  }

  private def refuse(ctx: Context, code: String, why: String): SdkError = {
    lock.synchronized {
      this.refused += 1
    }
    ctx.makeError(code, why)
  }

  // The secrets feature, where this SDK carries it, holds what it resolved or
  // bought; it is reached by name because a trimmed SDK has no such class.
  private def held(): String = {
    if (this.client == null) return null
    val it = this.client.features.iterator()
    while (it.hasNext) {
      val f = it.next()
      if ("secrets" == f.getName() && f.getActive()) {
        return try f.getClass.getMethod("credential").invoke(f) match {
          case s: String => s
          case _ => null
        } catch { case _: ReflectiveOperationException => null }
      }
    }
    null
  }
}

object HmacFeature {

  // The chosen scheme's format; none where the client authenticates some other way.
  def signingFormat(ctx: Context): JMap[String, Object] = {
    val scheme = OptionUtility.authScheme(ctx)
    if (scheme == null || "hmac" != scheme.get("kind")) null else Maps.map(scheme.get("hmac"))
  }

  // Where a caller sets the option a slot of the scheme reads.
  def slotPath(scheme: JMap[String, Object], slot: String): String = {
    val id = OptionUtility.slotId(scheme, slot)
    OptionUtility.path(if (id == null) slot else id)
  }

  def filled(value: Object): Boolean = value match {
    case s: String => s.nonEmpty
    case _ => false
  }

  private def str(v: Object): String = v match {
    case s: String => s
    case _ => ""
  }

  private def parts(v: Object): List[String] = v match {
    case l: JList[_] => l.toArray.toList.map(p => String.valueOf(p))
    case _ => Nil
  }

  // The bytes the transport sends, or the kind of a body it would have to buffer.
  def bodyBytes(ctx: Context, fetchdef: JMap[String, Object]): Object = {
    val body = fetchdef.get("body")
    if (body.isInstanceOf[InputStream] || (ctx.spec != null && ctx.spec.body.isInstanceOf[InputStream])) {
      return "stream"
    }
    if ("multipart" == Struct.getpath(ctx.point, java.util.List.of("body", "kind")) ||
        headerValue(fetchdef.get("headers"), "content-type").toLowerCase(java.util.Locale.ROOT)
          .startsWith("multipart/")) {
      return "multipart"
    }
    body match {
      case null => new Array[Byte](0)
      case b: Array[Byte] => b
      case other => String.valueOf(other).getBytes(StandardCharsets.UTF_8)
    }
  }

  def keyBytes(secret: String, decode: String): Array[Byte] = decode match {
    case "hex" =>
      if (HEX.matches(secret)) secret.grouped(2).map(h => Integer.parseInt(h, 16).toByte).toArray else null
    case "base64" =>
      try Base64.getDecoder.decode(secret) catch { case _: IllegalArgumentException => null }
    case _ => secret.getBytes(StandardCharsets.UTF_8)
  }

  def fill(parts: List[String], values: collection.Map[String, String]): String =
    parts.zipWithIndex.map { case (part, i) => if (0 == i % 2) part else values.getOrElse(part, "") }.mkString

  def encode(bytes: Array[Byte], output: String): String = output match {
    case "hex" => bytes.map(b => "%02x".format(b & 0xff)).mkString
    case "base64url" => Base64.getUrlEncoder.withoutPadding().encodeToString(bytes)
    case _ => Base64.getEncoder.encodeToString(bytes)
  }

  def stamp(ms: Long, time: String): String = time match {
    case "unixms" => ms.toString
    case "iso" => ISO.format(Instant.ofEpochMilli(ms))
    case _ => Math.floorDiv(ms, 1000L).toString
  }

  def digest(name: String, data: Array[Byte]): Array[Byte] =
    MessageDigest.getInstance(if ("sha512" == name) "SHA-512" else "SHA-256").digest(data)

  def hmac(name: String, key: Array[Byte], data: Array[Byte]): Array[Byte] = {
    val algorithm = if ("sha512" == name) "HmacSHA512" else "HmacSHA256"
    val mac = Mac.getInstance(algorithm)
    mac.init(new SecretKeySpec(key, algorithm))
    mac.doFinal(data)
  }

  private val HEX = "^(?:[0-9a-fA-F]{2})+$".r

  // toISOString's form: milliseconds always shown.
  private val ISO = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)

  private val RANDOM = new SecureRandom()

  private def random(n: Int): Array[Byte] = {
    val out = new Array[Byte](n)
    RANDOM.nextBytes(out)
    out
  }

  // The URL's host, its port shown only where it is not the scheme's default.
  private def host(at: URI): String = {
    val h = at.getHost
    if (h == null) return ""
    val dflt = ("http" == at.getScheme && 80 == at.getPort) || ("https" == at.getScheme && 443 == at.getPort)
    if (-1 == at.getPort || dflt) h else h + ":" + at.getPort
  }

  private def headerValue(headers: Object, name: String): String = headers match {
    case m: JMap[_, _] =>
      val it = m.asInstanceOf[JMap[Object, Object]].entrySet().iterator()
      while (it.hasNext) {
        val e = it.next()
        if (name == String.valueOf(e.getKey).toLowerCase(java.util.Locale.ROOT)) {
          return if (e.getValue == null) "" else String.valueOf(e.getValue)
        }
      }
      ""
    case _ => ""
  }

  // A copy, so the signature never lands in the spec a later attempt starts from.
  private def withHeader(headers: Object, name: String, value: String): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    headers match {
      case m: JMap[_, _] =>
        val it = m.asInstanceOf[JMap[Object, Object]].entrySet().iterator()
        while (it.hasNext) {
          val e = it.next()
          val k = String.valueOf(e.getKey)
          if (name != k.toLowerCase(java.util.Locale.ROOT)) out.put(k, e.getValue)
        }
      case _ =>
    }
    out.put(name, value)
    out
  }

  private object Maps {
    def map(v: Object): JMap[String, Object] = v match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ => null
    }
  }
}
