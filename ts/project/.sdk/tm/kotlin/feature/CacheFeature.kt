package KOTLINPACKAGE.feature

import java.security.SecureRandom
import java.util.function.Supplier
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.utility.Json
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.bareOf
import KOTLINPACKAGE.utility.headerText
import KOTLINPACKAGE.utility.release
import KOTLINPACKAGE.utility.struct.Struct

// Response caching for safe (read) requests, per client: see the features
// reference for the key, the write invalidation and the Cache-Control rules.
@Suppress("UNCHECKED_CAST")
class CacheFeature : BaseFeature("cache", "0.0.1", true) {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null
  private var secret: SecretKeySpec? = null

  // The store, the total of its entries' sizes and the activity tracking
  // (mirrors the ts client._cache record) change under the lock.
  private val lock = Any()
  private var store: MutableMap<String, CacheEntry> = linkedMapOf()
  private var size: Long = 0
  var hit = 0
  var miss = 0
  var bypass = 0

  private class CacheEntry {
    var expiry: Long = 0
    var scope: String = ""
    var size: Long = 0
    lateinit var snapshot: CacheSnapshot
  }

  private class CacheSnapshot {
    var status: Int = 0
    var statusText: String = ""
    var headers: MutableMap<String, Any?> = linkedMapOf()
    var text: String? = null
    var url: String? = null
    var empty: Boolean = false
    // Whether the body is these values rather than the text.
    var valued: Boolean = false
    var data: Any? = null
  }

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    if (!this.active) {
      return
    }

    this.store = linkedMapOf()
    this.size = 0
    val key = ByteArray(32)
    SecureRandom().nextBytes(key)
    this.secret = SecretKeySpec(key, "HmacSHA256")

    val inner: FetcherFn = ctx.utility!!.fetcher

    // A request to another origin is not the API's to keep.
    ctx.utility!!.fetcher = { ctx2, url, fetchdef ->
      if (null != bareOf(ctx2, url, fetchdef)) inner(ctx2, url, fetchdef)
      else through(ctx2, url, fetchdef, inner)
    }
  }

  private fun through(ctx: Context, url: String, fetchdef: MutableMap<String, Any?>, inner: FetcherFn): Any? {
    var method = "GET"
    val m = fetchdef["method"]
    if (m is String && "" != m) {
      method = m.uppercase()
    }

    var methods: List<String>? = FeatureOptions.foptStrList(this.options, "methods")
    if (methods == null) {
      methods = listOf("GET")
    }
    var cacheable = false
    for (cm in methods) {
      if (cm.uppercase() == method) {
        cacheable = true
        break
      }
    }
    if (!cacheable) {
      if (method in SAFE_METHODS) {
        return inner(ctx, url, fetchdef)
      }
      try {
        return inner(ctx, url, fetchdef)
      } finally {
        invalidate(url)
      }
    }

    // A link to a file is good for a while, and may be good once: a stored one
    // would answer the call that asks for a fresh one.
    if (ctx.point?.get("links") != null) {
      bypassed()
      return inner(ctx, url, fetchdef)
    }

    val key = "$method $url " + digest(ctx, fetchdef["headers"])
    val now = FeatureOptions.foptNow(this.options).getAsLong()

    val hitEntry = synchronized(this.lock) {
      val found = this.store[key]
      if (found == null) {
        null
      } else if (found.expiry <= now) {
        drop(key)
        null
      } else {
        this.hit++
        found
      }
    }
    if (hitEntry != null) {
      return replay(hitEntry.snapshot, body(hitEntry.snapshot))
    }

    val res: Any?
    try {
      res = inner(ctx, url, fetchdef)
    } catch (err: RuntimeException) {
      bypassed()
      throw err
    }

    var ttl = 0L
    if (storable(res)) {
      ttl = lifetime((res as Map<*, *>)["headers"], FeatureOptions.foptInt(this.options, "ttl", 5000).toLong())
    }

    if (ttl > 0) {
      val rm = res as Map<*, *>
      val told = Media.TextJson.unread(rm)
      val given: Any?
      try {
        given = if (Response.hasBody(rm)) (rm["json"] as? Supplier<*>)?.get() else null
      } catch (failed: Exception) {
        // Not stored: the operation meets the failure.
        bypassed()
        return LinkedHashMap<Any?, Any?>(rm).also { it["json"] = Supplier<Any?> { throw failed } }
      }
      val snapshot = snapshot(rm)
      val data = if (told) given else keep(snapshot, given)
      val entry = CacheEntry()
      entry.expiry = now + ttl
      entry.scope = scope(url)
      entry.size = sizeOf(snapshot)
      entry.snapshot = snapshot
      synchronized(this.lock) {
        if (sizeMax() < entry.size) {
          this.bypass++
        } else {
          put(key, entry)
          this.miss++
        }
      }
      return replay(snapshot, data)
    }

    bypassed()
    return res
  }

  private fun bypassed() {
    synchronized(this.lock) {
      this.bypass++
    }
  }

  // A header that a feature writes anew for each call is no part of the request.
  private fun digest(ctx: Context, headers: Any?): String {
    val percall = ctx.out["percall"] as? List<*> ?: emptyList<String>()
    val pairs = mutableListOf<Pair<String, String>>()
    if (headers is Map<*, *>) {
      for ((name, value) in headers) {
        if (value != null && name !in percall) {
          pairs.add(Pair(name.toString().lowercase(), headerText(name.toString(), value)))
        }
      }
    }
    pairs.sortWith(compareBy<Pair<String, String>> { it.first }.thenBy { it.second })
    val mac = Mac.getInstance("HmacSHA256")
    mac.init(this.secret)
    for ((name, value) in pairs) {
      mac.update("$name:$value\n".toByteArray(Charsets.UTF_8))
    }
    return mac.doFinal().joinToString("") { "%02x".format(it) }
  }

  private fun invalidate(url: String) {
    val path = scope(url)
    val collection = parent(path)
    synchronized(this.lock) {
      val dropped = this.store.filterValues { under(it.scope, path) || it.scope == collection }.keys.toList()
      for (key in dropped) {
        drop(key)
      }
    }
  }

  // A body the transport could not read as JSON passes through, for the operation to report.
  // A body that declares another type than JSON, or is too long, passes by unread.
  // An answer that says when to ask again is none for the request that does.
  private fun storable(res: Any?): Boolean {
    val status = FeatureOptions.fresStatus(res)
    if (status !in 200..299 || (202 == status && "" != FeatureOptions.fresHeader(res, "retry-after"))) {
      return false
    }
    val rm = res as Map<*, *>
    val text = rm["body"] as? String
    return rm["unreadable"] != true && json(res) && (text == null || text.length <= sizeMax())
  }

  private fun json(res: Any?): Boolean {
    val type = FeatureOptions.fresHeader(res, "content-type")
    return "" == type || Media.isJsonMedia(type)
  }

  private fun snapshot(res: Map<*, *>): CacheSnapshot {
    val snap = CacheSnapshot()
    snap.status = FeatureOptions.fresStatus(res)
    snap.statusText = res["statusText"] as? String ?: ""
    snap.text = res["body"] as? String
    snap.url = res["url"] as? String
    snap.empty = !Response.hasBody(res)
    if (snap.text == null && (snap.empty || res["json"] !is Supplier<*>)) {
      release(res)
    }
    val headers = res["headers"]
    if (headers is Map<*, *>) {
      for ((name, value) in headers) {
        snap.headers[name.toString().lowercase()] = value
      }
    }
    return snap
  }

  // replay builds a fresh transport-shaped response. Its body is the text the
  // transport read, or bytes when it read none, so a replay offers no text the
  // original did not.
  private fun replay(snap: CacheSnapshot, data: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    out["status"] = snap.status
    out["statusText"] = snap.statusText
    // Where the answer came from, which the cost feature checks before it reads a price.
    snap.url?.let { out["url"] = it }
    out["body"] = if (snap.empty) null else snap.text ?: Transfer.STAND_IN
    out["json"] = Supplier<Any?> { data }
    out["headers"] = LinkedHashMap(snap.headers)
    return out
  }

  // put and drop run under the lock. The oldest entries go first.
  private fun put(key: String, entry: CacheEntry) {
    drop(key)
    val max = FeatureOptions.foptInt(this.options, "max", 256)
    while (this.store.isNotEmpty() &&
      (this.store.size >= max || sizeMax() < this.size + entry.size)) {
      drop(this.store.keys.first())
    }
    this.store[key] = entry
    this.size += entry.size
  }

  private fun drop(key: String) {
    val entry = this.store.remove(key)
    if (entry != null) {
      this.size -= entry.size
    }
  }

  // No text where the store may hold no entry.
  private fun sizeMax(): Long =
    if (FeatureOptions.foptInt(this.options, "max", 256) < 1) -1L
    else FeatureOptions.foptNum(FeatureOptions.foptMap(this.options, "size"), "max", 33554432.0).toLong()

  companion object {
    private val SAFE_METHODS = listOf("GET", "HEAD")
    private val UNSTORED = listOf("no-store", "private", "no-cache")
    private val MAX_AGE = Regex("^max-age\\s*=\\s*\"?(\\d+)\"?$")

    // The configured ttl capped by the response's Cache-Control; zero when
    // the response may not be stored.
    private fun lifetime(headers: Any?, ttl: Long): Long {
      var control = ""
      if (headers is Map<*, *>) {
        for ((name, value) in headers) {
          if (name.toString().lowercase() == "cache-control") {
            control = value.toString().lowercase()
          }
        }
      }
      var life = ttl
      for (part in control.split(",")) {
        val directive = part.trim()
        if (directive in UNSTORED) {
          return 0
        }
        val secs = MAX_AGE.matchEntire(directive)?.groupValues?.get(1)?.toLongOrNull()
        if (secs != null) {
          life = minOf(life, secs * 1000)
        }
      }
      return life
    }

    private fun scope(url: String): String = url.split(Regex("[?#]"), 2)[0].trimEnd('/')

    private fun parent(scope: String): String {
      val scheme = scope.indexOf("://")
      val root = if (scheme < 0) 0 else scope.indexOf('/', scheme + 3)
      if (root < 0) {
        return scope
      }
      return scope.substring(0, maxOf(scope.lastIndexOf('/'), root))
    }

    private fun under(scope: String, prefix: String): Boolean =
      scope == prefix || scope.startsWith("$prefix/")

    // The body of this answer, once the snapshot has it too. It keeps the
    // text where reading it gives what the answer's json gave, else a copy of
    // those values.
    private fun keep(snap: CacheSnapshot, given: Any?): Any? {
      if (snap.text != null) {
        val data = body(snap)
        if (same(data, given)) {
          return data
        }
      }
      snap.valued = true
      snap.data = Struct.clone(given)
      return body(snap)
    }

    // A body of one answer's own.
    private fun body(snap: CacheSnapshot): Any? =
      if (snap.valued) Struct.clone(snap.data) else Json.parseOrNull(snap.text?.let { Media.jsonText(it) })

    // Whether two bodies are the same in kind, in value and in order, which
    // Map.equals does not read. What the parser never makes is not the same.
    private fun same(a: Any?, b: Any?): Boolean {
      if (a == null || b == null) {
        return a == null && b == null
      }
      if (a.javaClass != b.javaClass) {
        return false
      }
      return when (a) {
        is LinkedHashMap<*, *> -> {
          val other = b as Map<*, *>
          same(ArrayList(a.keys), ArrayList(other.keys)) && same(ArrayList(a.values), ArrayList(other.values))
        }
        is ArrayList<*> -> {
          val other = b as List<*>
          a.size == other.size && a.indices.all { same(a[it], other[it]) }
        }
        is String, is Long, is Double, is Boolean -> a == b
        else -> false
      }
    }

    private fun sizeOf(snap: CacheSnapshot): Long {
      val size = (snap.text ?: "").length.toLong()
      return if (snap.valued) size + Struct.jsonify(snap.data, mapOf("indent" to 0)).length else size
    }
  }
}
