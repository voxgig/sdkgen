package SCALAPACKAGE.feature

import java.nio.charset.StandardCharsets
import java.security.SecureRandom
import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.function.Supplier
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import SCALAPACKAGE.core.{Context, FetcherFn, Response, SdkClient}
import SCALAPACKAGE.utility.{Fetcher, Json, Media, Origin, Plain, Transfer}
import SCALAPACKAGE.utility.struct.Struct

// Response caching for safe (read) requests, per client: see the features
// reference for the key, the write invalidation and the Cache-Control rules.
class CacheFeature extends BaseFeature("cache", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null
  private var secret: SecretKeySpec = null

  // The store, the total of its entries' sizes and the activity tracking
  // (mirrors the ts client._cache record) change under the lock.
  private val lock = new Object()
  private var store: JMap[String, CacheFeature.CacheEntry] = null
  var size: Long = 0
  var hit: Int = 0
  var miss: Int = 0
  var bypass: Int = 0

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    if (!this.active) {
      return
    }

    this.store = new LinkedHashMap[String, CacheFeature.CacheEntry]()
    this.size = 0
    val bytes = new Array[Byte](32)
    new SecureRandom().nextBytes(bytes)
    this.secret = new SecretKeySpec(bytes, "HmacSHA256")

    val inner: FetcherFn = ctx.utility.fetcher

    // A request to another origin is not the API's to keep.
    ctx.utility.fetcher = (ctx2, url, fetchdef) =>
      if (Origin.bareOf(ctx2, url, fetchdef) != null) inner(ctx2, url, fetchdef) else through(ctx2, url, fetchdef, inner)
  }

  private def through(ctx: Context, url: String, fetchdef: JMap[String, Object],
      inner: FetcherFn): Object = {

    var method = "GET"
    val m = fetchdef.get("method")
    m match {
      case s: String if s != "" => method = s.toUpperCase(java.util.Locale.ROOT)
      case _ =>
    }

    var methods = FeatureOptions.foptStrList(this.options, "methods")
    if (methods == null) {
      methods = java.util.List.of("GET")
    }
    var cacheable = false
    val mit = methods.iterator()
    while (!cacheable && mit.hasNext) {
      val cm = mit.next()
      if (cm.toUpperCase(java.util.Locale.ROOT).equals(method)) {
        cacheable = true
      }
    }
    if (!cacheable) {
      if (CacheFeature.SafeMethods.contains(method)) {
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
    if (ctx.point != null && ctx.point.get("links") != null) {
      bypassed()
      return inner(ctx, url, fetchdef)
    }

    val key = method + " " + url + " " + digest(ctx, fetchdef.get("headers"))
    val now = FeatureOptions.foptNow(this.options).getAsLong()

    val hitEntry = lock.synchronized {
      val entry = this.store.get(key)
      if (entry != null && entry.expiry > now) {
        this.hit += 1
        entry
      }
      else {
        drop(key)
        null
      }
    }
    if (hitEntry != null) {
      return replay(hitEntry.snapshot, CacheFeature.body(hitEntry.snapshot))
    }

    var res: Object = null
    try {
      res = inner(ctx, url, fetchdef)
    } catch {
      case err: RuntimeException =>
        bypassed()
        throw err
    }

    var ttl = 0L
    if (storable(res)) {
      ttl = CacheFeature.lifetime(res.asInstanceOf[JMap[String, Object]].get("headers"),
        FeatureOptions.foptInt(this.options, "ttl", 5000).toLong)
    }

    if (ttl > 0) {
      val rm = res.asInstanceOf[JMap[String, Object]]
      val told = Media.TextJson.unread(rm)
      val read: Object =
        try if (Response.hasBody(rm)) CacheFeature.jsonOf(rm) else null
        catch {
          case failed: RuntimeException =>
            // Not stored: the operation meets the failure.
            bypassed()
            val js: Supplier[Object] = () => throw failed
            val out = new LinkedHashMap[String, Object](rm)
            out.put("json", js)
            return out
        }
      val snapshot = this.snapshot(rm)
      val data = if (told) read else CacheFeature.keep(snapshot, read)
      val entry = new CacheFeature.CacheEntry()
      entry.expiry = now + ttl
      entry.scope = CacheFeature.scope(url)
      entry.size = CacheFeature.sizeOf(snapshot)
      entry.snapshot = snapshot
      lock.synchronized {
        if (sizeMax() < entry.size) {
          this.bypass += 1
        }
        else {
          put(key, entry)
          this.miss += 1
        }
      }
      return replay(snapshot, data)
    }

    bypassed()
    res
  }

  private def bypassed(): Unit = lock.synchronized {
    this.bypass += 1
  }

  // A header that a feature writes anew for each call is no part of the request.
  private def digest(ctx: Context, headers: Object): String = {
    val percall: JList[_] = ctx.out.get("percall") match { case names: JList[_] => names; case _ => new ArrayList[Object]() }
    val pairs = new ArrayList[(String, String)]()
    headers match {
      case hm: JMap[_, _] =>
        val it = hm.entrySet().iterator()
        while (it.hasNext) {
          val h = it.next()
          if (h.getValue != null && !percall.contains(String.valueOf(h.getKey))) {
            val name = String.valueOf(h.getKey).toLowerCase(java.util.Locale.ROOT)
            pairs.add((name, Plain.headerText(name, h.getValue)))
          }
        }
      case _ =>
    }
    val sorted = pairs.toArray(new Array[(String, String)](0)).sortBy(identity)
    val mac = Mac.getInstance("HmacSHA256")
    mac.init(this.secret)
    for ((name, value) <- sorted) {
      mac.update((name + ":" + value + "\n").getBytes(StandardCharsets.UTF_8))
    }
    mac.doFinal().map(b => f"$b%02x").mkString
  }

  private def invalidate(url: String): Unit = {
    val path = CacheFeature.scope(url)
    val collection = CacheFeature.parent(path)
    lock.synchronized {
      val dropped = new ArrayList[String]()
      val it = this.store.entrySet().iterator()
      while (it.hasNext) {
        val e = it.next()
        if (CacheFeature.under(e.getValue.scope, path) || e.getValue.scope == collection) {
          dropped.add(e.getKey)
        }
      }
      dropped.forEach(k => drop(k))
    }
  }

  // put and drop run under the lock. The oldest entries go first.
  private def put(key: String, entry: CacheFeature.CacheEntry): Unit = {
    drop(key)
    val max = FeatureOptions.foptInt(this.options, "max", 256)
    while (!this.store.isEmpty &&
      (this.store.size() >= max || sizeMax() < this.size + entry.size)) {
      drop(this.store.keySet().iterator().next())
    }
    this.store.put(key, entry)
    this.size += entry.size
  }

  private def drop(key: String): Unit = {
    val entry = this.store.remove(key)
    if (entry != null) {
      this.size -= entry.size
    }
  }

  // No text where the store may hold no entry.
  private def sizeMax(): Long =
    if (FeatureOptions.foptInt(this.options, "max", 256) < 1) -1L
    else FeatureOptions.foptNum(FeatureOptions.foptMap(this.options, "size"), "max", 33554432).toLong

  // A body the transport could not read as JSON passes through, for the operation to report.
  // A body that declares another type than JSON, or is too long, passes by unread.
  // An answer that says when to ask again is none for the request that does.
  private def storable(res: Object): Boolean = {
    val status = FeatureOptions.fresStatus(res)
    if (status < 200 || status >= 300 || (202 == status && "" != FeatureOptions.fresHeader(res, "retry-after"))) {
      return false
    }
    val rm = res.asInstanceOf[JMap[String, Object]]
    java.lang.Boolean.TRUE != rm.get("unreadable") && json(res) && (rm.get("body") match {
      case text: String => text.length <= sizeMax()
      case _ => true
    })
  }

  private def json(res: Object): Boolean = {
    val ctype = FeatureOptions.fresHeader(res, "content-type")
    "" == ctype || Media.isJsonMedia(ctype)
  }

  private def snapshot(res: JMap[String, Object]): CacheFeature.CacheSnapshot = {
    val snap = new CacheFeature.CacheSnapshot()
    snap.status = FeatureOptions.fresStatus(res)
    res.get("statusText") match {
      case st: String => snap.statusText = st
      case _ =>
    }
    snap.empty = !Response.hasBody(res)
    res.get("body") match {
      case text: String => snap.text = text
      case _ => if (snap.empty || !res.get("json").isInstanceOf[Supplier[_]]) Fetcher.closeBody(res)
    }
    res.get("headers") match {
      case hm: JMap[_, _] =>
        val it = hm.entrySet().iterator()
        while (it.hasNext) {
          val h = it.next()
          snap.headers.put(String.valueOf(h.getKey).toLowerCase(java.util.Locale.ROOT), h.getValue.asInstanceOf[Object])
        }
      case _ =>
    }
    res.get("url") match {
      case url: String => snap.url = url
      case _ =>
    }
    snap
  }

  // replay builds a fresh transport-shaped response. Its body is the text the
  // transport read, or bytes when it read none, so a replay offers no text the
  // original did not.
  private def replay(snap: CacheFeature.CacheSnapshot, data: Object): JMap[String, Object] = {
    val headers = new LinkedHashMap[String, Object](snap.headers)
    val out = new LinkedHashMap[String, Object]()
    out.put("status", java.lang.Integer.valueOf(snap.status))
    out.put("statusText", snap.statusText)
    // Where the answer came from, which the cost feature checks before it reads a price.
    if (snap.url != null) out.put("url", snap.url)
    out.put("body", if (snap.empty) null else if (snap.text == null) Transfer.StandIn else snap.text)
    val js: Supplier[Object] = () => data
    out.put("json", js)
    out.put("headers", headers)
    out
  }
}


object CacheFeature {
  private val SafeMethods = Set("GET", "HEAD")
  private val Unstored = Set("no-store", "private", "no-cache")
  private val MaxAge = "^max-age\\s*=\\s*\"?(\\d+)\"?$".r

  private class CacheEntry {
    var expiry: Long = 0
    var scope: String = ""
    var size: Long = 0
    var snapshot: CacheSnapshot = null
  }

  private class CacheSnapshot {
    var status: Int = 0
    var statusText: String = ""
    var headers: JMap[String, Object] = new LinkedHashMap[String, Object]()
    var text: String = null
    var url: String = null
    var empty: Boolean = false
    // Whether the body is these values rather than the text.
    var valued: Boolean = false
    var data: Object = null
  }

  // The configured ttl capped by the response's Cache-Control; zero when the
  // response may not be stored.
  private def lifetime(headers: Object, ttl: Long): Long = {
    var control = ""
    headers match {
      case hm: JMap[_, _] =>
        val it = hm.entrySet().iterator()
        while (it.hasNext) {
          val h = it.next()
          if (String.valueOf(h.getKey).toLowerCase(java.util.Locale.ROOT) == "cache-control") {
            control = String.valueOf(h.getValue).toLowerCase(java.util.Locale.ROOT)
          }
        }
      case _ =>
    }
    val directives = control.split(",").map(_.trim)
    if (directives.exists(Unstored.contains)) {
      0L
    } else {
      directives.foldLeft(ttl) { (life, directive) =>
        directive match {
          case MaxAge(secs) => secs.toLongOption.fold(life)(n => math.min(life, n * 1000))
          case _ => life
        }
      }
    }
  }

  private def scope(url: String): String = {
    var out = url.split("[?#]", 2)(0)
    while (out.endsWith("/")) {
      out = out.substring(0, out.length - 1)
    }
    out
  }

  private def parent(scope: String): String = {
    val scheme = scope.indexOf("://")
    val root = if (scheme < 0) 0 else scope.indexOf('/', scheme + 3)
    if (root < 0) scope else scope.substring(0, math.max(scope.lastIndexOf('/'), root))
  }

  private def under(scope: String, prefix: String): Boolean =
    scope == prefix || scope.startsWith(prefix + "/")

  private def jsonOf(res: JMap[String, Object]): Object = res.get("json") match {
    case js: Supplier[_] => js.asInstanceOf[Supplier[Object]].get()
    case _ => null
  }

  // The body of this answer, once the snapshot has it too. It keeps the text
  // where reading it gives what the answer's json gave, else a copy of those
  // values.
  private def keep(snap: CacheSnapshot, read: Object): Object = {
    if (snap.text != null) {
      val data = body(snap)
      if (same(data, read)) {
        return data
      }
    }
    snap.valued = true
    snap.data = Struct.clone(read)
    body(snap)
  }

  // A body of one answer's own.
  private def body(snap: CacheSnapshot): Object =
    if (snap.valued) Struct.clone(snap.data) else Json.parseOrNull(Media.jsonText(snap.text))

  // Whether two bodies are the same in kind, in value and in order, which
  // Map.equals does not read. What the parser never makes is not the same.
  private def same(a: Object, b: Object): Boolean = {
    if (a == null || b == null) {
      return (a eq null) && (b eq null)
    }
    if (a.getClass ne b.getClass) {
      return false
    }
    a match {
      case m: LinkedHashMap[_, _] =>
        val other = b.asInstanceOf[JMap[Object, Object]]
        same(new ArrayList[Object](m.asInstanceOf[JMap[Object, Object]].keySet()), new ArrayList[Object](other.keySet())) &&
          same(new ArrayList[Object](m.asInstanceOf[JMap[Object, Object]].values()), new ArrayList[Object](other.values()))
      case l: ArrayList[_] =>
        val other = b.asInstanceOf[JList[Object]]
        l.size() == other.size() &&
          (0 until l.size()).forall(i => same(l.get(i).asInstanceOf[Object], other.get(i)))
      case _: String | _: java.lang.Long | _: java.lang.Double | _: java.lang.Boolean => a.equals(b)
      case _ => false
    }
  }

  private def sizeOf(snap: CacheSnapshot): Long = {
    val size = if (snap.text == null) 0L else snap.text.length.toLong
    if (snap.valued) size + Struct.jsonify(snap.data, java.util.Map.of("indent", 0)).length else size
  }
}
