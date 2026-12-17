package KOTLINPACKAGE.feature

import java.io.InputStream
import java.net.URI
import java.security.MessageDigest
import java.security.SecureRandom
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.CleanConfig
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.struct.Struct

// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.
class HmacFeature : BaseFeature("hmac", "0.0.1", true) {

  private var client: SdkClient? = null
  // Public, so a suite can sign as another format.
  var format: Map<String, Any?>? = null

  // Activity tracking (mirrors the ts client._hmac record).
  private val lock = Any()
  var signed = 0
  var refused = 0

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.active = FeatureOptions.foptBool(options, "active", false)

    if (!this.active) {
      return
    }

    val format = signingFormat(ctx) ?: return
    this.format = format

    // The signature's header is masked by its name, as a credential header is.
    val header = format["header"].toString()
    val cfg = ctx.cleancfg
    if (cfg is CleanConfig && !ctx.utility!!.cleanSecret(ctx, header, "")) {
      cfg.keys.add(header.replace("-", "").replace("_", ""))
    }

    val inner: FetcherFn = ctx.utility!!.fetcher
    ctx.utility!!.fetcher = { ctx2, url, fetchdef -> inner(ctx2, url, sign(ctx2, url, fetchdef)) }

    // The base transport asks it to sign each redirect hop it follows itself.
    ctx.client?.signer = { ctx2, url, fetchdef -> sign(ctx2, url, fetchdef) }
  }

  @Suppress("UNCHECKED_CAST")
  private fun sign(ctx: Context, url: String, fetchdef: MutableMap<String, Any?>): MutableMap<String, Any?> {
    val format = this.format!!
    val testmode = true == Option.option(ctx, Option.DERIVED.testmode)

    val scheme = Option.authScheme(ctx)
    val secret = Option.slotOption(ctx, scheme, "secret") as? String ?: ""

    val held = held()
    val id = if (filled(held)) held!! else (Option.slotOption(ctx, scheme, "id") as? String ?: "")
    if ("" == id || "" == secret) {
      if (testmode) {
        return fetchdef
      }
      throw refuse(ctx, "hmac_credential", "the hmac scheme signs with the " + slotPath(scheme, "id") +
        " and " + slotPath(scheme, "secret") + " options, and " +
        slotPath(scheme, if ("" != id) "secret" else "id") + " is not set")
    }

    val key = keyBytes(secret, format["decode"].toString())
      ?: throw refuse(ctx, "hmac_secret", "the " + slotPath(scheme, "secret") + " option is not " +
        format["decode"])

    val signParts = format["sign"] as List<Any?>
    val valueParts = format["value"] as List<Any?>
    val hashed = signParts.contains("bodyhash") || valueParts.contains("bodyhash")
    val body: Any = if (hashed) bodyBytes(ctx, fetchdef) else ByteArray(0)
    if (body is String) {
      throw refuse(ctx, "hmac_body", "the hmac scheme hashes the body it signs, and a " +
        body + " body cannot be hashed without buffering it")
    }

    val seamNonce = if (testmode) Option.option(ctx, Option.OPTION["system.nonce"]) else null
    val seamNow = if (testmode) Option.option(ctx, Option.OPTION["system.now"]) else null
    val nonce = format["nonce"] as Map<String, Any?>
    val bodyFormat = format["body"] as Map<String, Any?>
    val at = URI(url)
    val path = at.rawPath ?: ""
    val query = at.rawQuery ?: ""
    val values = linkedMapOf(
      "method" to (fetchdef["method"] as? String ?: "GET").uppercase(),
      "path" to path + (if ("path+query" == format["path"] && "" != query) "?$query" else ""),
      "query" to query,
      "host" to host(at),
      "contenttype" to headerValue(fetchdef["headers"], "content-type"),
      "nonce" to (seamNonce as? String ?: encode(random((nonce["bytes"] as Number).toInt()),
        nonce["output"].toString())),
      "timestamp" to stamp(if (seamNow is Number) (seamNow.toDouble() * 1000).toLong()
        else System.currentTimeMillis(), format["time"].toString()),
      "bodyhash" to (if (hashed) encode(digest(bodyFormat["digest"].toString(), body as ByteArray),
        bodyFormat["output"].toString()) else ""),
      "id" to id,
    )
    values["signature"] = encode(hmac(format["digest"].toString(), key,
      fill(signParts, values).toByteArray(Charsets.UTF_8)), format["output"].toString())

    synchronized(this.lock) {
      this.signed++
    }
    val out = LinkedHashMap(fetchdef)
    out["headers"] = withHeader(fetchdef["headers"], format["header"].toString(), fill(valueParts, values))
    return out
  }

  private fun refuse(ctx: Context, code: String, why: String): SdkError {
    synchronized(this.lock) {
      this.refused++
    }
    return ctx.makeError(code, why)
  }

  // The secrets feature, where this SDK carries it, holds what it resolved or
  // bought; it is reached by name because a trimmed SDK has no such class.
  private fun held(): String? {
    val secrets = this.client?.features?.firstOrNull { "secrets" == it.name && it.active } ?: return null
    return try {
      secrets.javaClass.getMethod("credential").invoke(secrets) as? String
    } catch (e: ReflectiveOperationException) {
      null
    }
  }

  companion object {

    // The chosen scheme's format; none where the client authenticates some other way.
    @Suppress("UNCHECKED_CAST")
    fun signingFormat(ctx: Context): Map<String, Any?>? {
      val scheme = Option.authScheme(ctx)
      return if ("hmac" != scheme?.get("kind")) null else scheme["hmac"] as? Map<String, Any?>
    }

    // Where a caller sets the option a slot of the scheme reads.
    fun slotPath(scheme: Map<String, Any?>?, slot: String): String =
      Option.path(Option.slotId(scheme, slot) ?: slot)

    fun filled(value: Any?): Boolean = value is String && "" != value

    // The bytes the transport sends, or the kind of a body it would have to buffer.
    fun bodyBytes(ctx: Context, fetchdef: Map<String, Any?>): Any {
      val body = fetchdef["body"]
      if (body is InputStream || ctx.spec?.body is InputStream) {
        return "stream"
      }
      if ("multipart" == Struct.getpath(ctx.point, listOf("body", "kind")) ||
        headerValue(fetchdef["headers"], "content-type").lowercase().startsWith("multipart/")) {
        return "multipart"
      }
      return when (body) {
        null -> ByteArray(0)
        is ByteArray -> body
        else -> body.toString().toByteArray(Charsets.UTF_8)
      }
    }

    fun keyBytes(secret: String, decode: String): ByteArray? {
      if ("hex" == decode) {
        return if (HEX.matches(secret)) secret.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
          else null
      }
      if ("base64" == decode) {
        return try {
          Base64.getDecoder().decode(secret)
        } catch (e: IllegalArgumentException) {
          null
        }
      }
      return secret.toByteArray(Charsets.UTF_8)
    }

    fun fill(parts: List<Any?>, values: Map<String, String>): String =
      parts.mapIndexed { i, part -> if (0 == i % 2) part.toString() else values[part.toString()] ?: "" }
        .joinToString("")

    fun encode(bytes: ByteArray, output: String): String {
      if ("hex" == output) {
        return bytes.joinToString("") { String.format("%02x", it.toInt() and 0xff) }
      }
      return if ("base64url" == output) Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        else Base64.getEncoder().encodeToString(bytes)
    }

    fun stamp(ms: Long, time: String): String = when (time) {
      "unixms" -> ms.toString()
      "iso" -> ISO.format(Instant.ofEpochMilli(ms))
      else -> Math.floorDiv(ms, 1000L).toString()
    }

    fun digest(name: String, data: ByteArray): ByteArray =
      MessageDigest.getInstance(if ("sha512" == name) "SHA-512" else "SHA-256").digest(data)

    fun hmac(name: String, key: ByteArray, data: ByteArray): ByteArray {
      val algorithm = if ("sha512" == name) "HmacSHA512" else "HmacSHA256"
      val mac = Mac.getInstance(algorithm)
      mac.init(SecretKeySpec(key, algorithm))
      return mac.doFinal(data)
    }

    private val HEX = Regex("^(?:[0-9a-fA-F]{2})+$")

    // toISOString's form: milliseconds always shown.
    private val ISO = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)

    private val RANDOM = SecureRandom()

    private fun random(n: Int): ByteArray = ByteArray(n).also { RANDOM.nextBytes(it) }

    // The URL's host, its port shown only where it is not the scheme's default.
    private fun host(at: URI): String {
      val host = at.host ?: return ""
      val dflt = ("http" == at.scheme && 80 == at.port) || ("https" == at.scheme && 443 == at.port)
      return if (-1 == at.port || dflt) host else host + ":" + at.port
    }

    private fun headerValue(headers: Any?, name: String): String =
      (headers as? Map<*, *>)?.entries?.firstOrNull { name == it.key.toString().lowercase() }
        ?.value?.toString() ?: ""

    // A copy, so the signature never lands in the spec a later attempt starts from.
    private fun withHeader(headers: Any?, name: String, value: String): MutableMap<String, Any?> {
      val out = linkedMapOf<String, Any?>()
      for ((k, v) in (headers as? Map<*, *>) ?: emptyMap<Any?, Any?>()) {
        if (name != k.toString().lowercase()) {
          out[k.toString()] = v
        }
      }
      out[name] = value
      return out
    }
  }
}
