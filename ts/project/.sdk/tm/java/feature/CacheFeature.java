package JAVAPACKAGE.feature;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Supplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Json;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;

// Response caching for safe (read) requests, per client: see the features
// reference for the key, the write invalidation and the Cache-Control rules.
@SuppressWarnings({"unchecked"})
public class CacheFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;
  private SecretKeySpec secret;

  private static final List<String> SAFE_METHODS = List.of("GET", "HEAD");
  private static final List<String> UNSTORED = List.of("no-store", "private", "no-cache");
  private static final Pattern MAX_AGE = Pattern.compile("^max-age\\s*=\\s*\"?(\\d+)\"?$");

  // The store, the total of its entries' sizes and the activity tracking
  // (mirrors the ts client._cache record) change under the lock.
  private final Object lock = new Object();
  private Map<String, CacheEntry> store;
  private long size = 0;
  public int hit = 0;
  public int miss = 0;
  public int bypass = 0;

  private static final class CacheEntry {
    long expiry;
    String scope;
    long size;
    CacheSnapshot snapshot;
  }

  private static final class CacheSnapshot {
    int status;
    String statusText = "";
    Map<String, Object> headers = new LinkedHashMap<>();
    String text;
    String url;
    boolean empty;
    // Whether the body is these values rather than the text.
    boolean valued;
    Object data;
  }

  public CacheFeature() {
    super("cache", "0.0.1", true);
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.options = options;
    this.active = FeatureOptions.foptBool(options, "active", false);

    if (!this.active) {
      return;
    }

    this.store = new LinkedHashMap<>();
    this.size = 0;
    byte[] key = new byte[32];
    new SecureRandom().nextBytes(key);
    this.secret = new SecretKeySpec(key, "HmacSHA256");

    final Utility.FetcherFn inner = ctx.utility.fetcher;

    // A request to another origin is not the API's to keep.
    ctx.utility.fetcher = (ctx2, url, fetchdef) -> null != Origin.bareOf(ctx2, url, fetchdef)
        ? inner.fetch(ctx2, url, fetchdef) : through(ctx2, url, fetchdef, inner);
  }

  private Object through(Context ctx, String url, Map<String, Object> fetchdef,
      Utility.FetcherFn inner) {

    String method = "GET";
    Object m = fetchdef.get("method");
    if (m instanceof String && !"".equals(m)) {
      method = ((String) m).toUpperCase(Locale.ROOT);
    }

    List<String> methods = FeatureOptions.foptStrList(this.options, "methods");
    if (methods == null) {
      methods = List.of("GET");
    }
    boolean cacheable = false;
    for (String cm : methods) {
      if (cm.toUpperCase(Locale.ROOT).equals(method)) {
        cacheable = true;
        break;
      }
    }
    if (!cacheable) {
      if (SAFE_METHODS.contains(method)) {
        return inner.fetch(ctx, url, fetchdef);
      }
      try {
        return inner.fetch(ctx, url, fetchdef);
      }
      finally {
        invalidate(url);
      }
    }

    // A link to a file is good for a while, and may be good once: a stored one
    // would answer the call that asks for a fresh one.
    if (ctx.point != null && ctx.point.get("links") != null) {
      bypassed();
      return inner.fetch(ctx, url, fetchdef);
    }

    String key = method + " " + url + " " + digest(ctx, fetchdef.get("headers"));
    long now = FeatureOptions.foptNow(this.options).getAsLong();

    CacheEntry hitEntry;
    synchronized (this.lock) {
      hitEntry = this.store.get(key);
      if (hitEntry != null && hitEntry.expiry <= now) {
        drop(key);
        hitEntry = null;
      }
      if (hitEntry != null) {
        this.hit++;
      }
    }
    if (hitEntry != null) {
      return replay(hitEntry.snapshot, body(hitEntry.snapshot));
    }

    Object res;
    try {
      res = inner.fetch(ctx, url, fetchdef);
    }
    catch (RuntimeException err) {
      bypassed();
      throw err;
    }

    long ttl = 0;
    if (storable(res)) {
      ttl = lifetime(((Map<String, Object>) res).get("headers"),
          FeatureOptions.foptInt(this.options, "ttl", 5000));
    }

    if (0 < ttl) {
      Map<String, Object> answer = (Map<String, Object>) res;
      boolean told = Media.TextJson.unread(answer);
      Object given;
      try {
        given = answer.get("json") instanceof Supplier<?> json && Response.hasBody(answer) ? json.get() : null;
      }
      catch (RuntimeException failed) {
        // Not stored: the operation meets the failure.
        bypassed();
        Map<String, Object> failing = new LinkedHashMap<>(answer);
        failing.put("json", (Supplier<Object>) () -> {
          throw failed;
        });
        return failing;
      }
      CacheSnapshot snapshot = snapshot(answer);
      Object data = told ? given : keep(snapshot, given);
      CacheEntry entry = new CacheEntry();
      entry.expiry = now + ttl;
      entry.scope = scope(url);
      entry.size = size(snapshot);
      entry.snapshot = snapshot;
      synchronized (this.lock) {
        if (sizeMax() < entry.size) {
          this.bypass++;
        }
        else {
          put(key, entry);
          this.miss++;
        }
      }
      return replay(snapshot, data);
    }

    bypassed();
    return res;
  }

  private void bypassed() {
    synchronized (this.lock) {
      this.bypass++;
    }
  }

  // A header that a feature writes anew for each call is no part of the request.
  private String digest(Context ctx, Object headers) {
    List<?> percall = (List<?>) ctx.out.getOrDefault("percall", Collections.emptyList());
    List<String[]> pairs = new ArrayList<>();
    if (headers instanceof Map) {
      for (Map.Entry<?, ?> h : ((Map<?, ?>) headers).entrySet()) {
        if (h.getValue() != null && !percall.contains(h.getKey())) {
          String name = String.valueOf(h.getKey());
          pairs.add(new String[] {name.toLowerCase(Locale.ROOT), Plain.headerText(name, h.getValue())});
        }
      }
    }
    pairs.sort((a, b) -> a[0].equals(b[0]) ? a[1].compareTo(b[1]) : a[0].compareTo(b[0]));
    try {
      Mac mac = Mac.getInstance("HmacSHA256");
      mac.init(this.secret);
      for (String[] p : pairs) {
        mac.update((p[0] + ":" + p[1] + "\n").getBytes(StandardCharsets.UTF_8));
      }
      StringBuilder hex = new StringBuilder();
      for (byte b : mac.doFinal()) {
        hex.append(String.format("%02x", b));
      }
      return hex.toString();
    }
    catch (GeneralSecurityException err) {
      throw new IllegalStateException(err);
    }
  }

  private void invalidate(String url) {
    String path = scope(url);
    String collection = parent(path);
    synchronized (this.lock) {
      for (Map.Entry<String, CacheEntry> e : new ArrayList<>(this.store.entrySet())) {
        String held = e.getValue().scope;
        if (under(held, path) || held.equals(collection)) {
          drop(e.getKey());
        }
      }
    }
  }

  // The configured ttl capped by the response's Cache-Control; zero when the
  // response may not be stored.
  private static long lifetime(Object headers, long ttl) {
    String control = "";
    for (Map.Entry<?, ?> h : (headers instanceof Map<?, ?> m ? m : Map.of()).entrySet()) {
      if ("cache-control".equals(String.valueOf(h.getKey()).toLowerCase(Locale.ROOT))) {
        control = String.valueOf(h.getValue()).toLowerCase(Locale.ROOT);
      }
    }
    long life = ttl;
    for (String part : control.split(",")) {
      String directive = part.trim();
      if (UNSTORED.contains(directive)) {
        return 0;
      }
      Matcher age = MAX_AGE.matcher(directive);
      if (age.matches()) {
        try {
          life = Math.min(life, Long.parseLong(age.group(1)) * 1000);
        }
        catch (NumberFormatException err) {
          continue;
        }
      }
    }
    return life;
  }

  private static String scope(String url) {
    String out = url.split("[?#]", 2)[0];
    while (out.endsWith("/")) {
      out = out.substring(0, out.length() - 1);
    }
    return out;
  }

  private static String parent(String scope) {
    int scheme = scope.indexOf("://");
    int root = scheme < 0 ? 0 : scope.indexOf('/', scheme + 3);
    if (root < 0) {
      return scope;
    }
    return scope.substring(0, Math.max(scope.lastIndexOf('/'), root));
  }

  private static boolean under(String scope, String prefix) {
    return scope.equals(prefix) || scope.startsWith(prefix + "/");
  }

  // A body the transport could not read as JSON passes through, for the operation to report.
  // A body that declares another type than JSON, or is too long, passes by unread.
  // An answer that says when to ask again is none for the request that does.
  private boolean storable(Object res) {
    int status = FeatureOptions.fresStatus(res);
    if (status < 200 || 300 <= status
        || (202 == status && !"".equals(FeatureOptions.fresHeader(res, "retry-after")))) {
      return false;
    }
    Map<String, Object> rm = (Map<String, Object>) res;
    return !Boolean.TRUE.equals(rm.get("unreadable")) && json(res)
        && !(rm.get("body") instanceof String text && sizeMax() < text.length());
  }

  private boolean json(Object res) {
    String type = FeatureOptions.fresHeader(res, "content-type");
    return "".equals(type) || Media.isJsonMedia(type);
  }

  private CacheSnapshot snapshot(Map<String, Object> res) {
    CacheSnapshot snap = new CacheSnapshot();
    snap.status = FeatureOptions.fresStatus(res);
    if (res.get("statusText") instanceof String statusText) {
      snap.statusText = statusText;
    }
    snap.empty = !Response.hasBody(res);
    if (res.get("body") instanceof String text) {
      snap.text = text;
    }
    else if (snap.empty || !(res.get("json") instanceof Supplier)) {
      Fetcher.release(res);
    }
    if (res.get("headers") instanceof Map<?, ?> headers) {
      for (Map.Entry<?, ?> h : headers.entrySet()) {
        snap.headers.put(String.valueOf(h.getKey()).toLowerCase(Locale.ROOT), h.getValue());
      }
    }
    if (res.get("url") instanceof String url) {
      snap.url = url;
    }
    return snap;
  }

  // The body of this answer, once the snapshot has it too. It keeps the text
  // where reading it gives what the answer's json gave, else a copy of those
  // values.
  private static Object keep(CacheSnapshot snap, Object given) {
    if (null != snap.text) {
      Object data = body(snap);
      if (same(data, given)) {
        return data;
      }
    }
    snap.valued = true;
    snap.data = Struct.clone(given);
    return body(snap);
  }

  // A body of one answer's own.
  private static Object body(CacheSnapshot snap) {
    return snap.valued ? Struct.clone(snap.data) : Json.parseOrNull(Media.jsonText(snap.text));
  }

  // Whether two bodies are the same in kind, in value and in order, which
  // Map.equals does not read. What the parser never makes is not the same.
  private static boolean same(Object a, Object b) {
    if (a == null || b == null) {
      return a == b;
    }
    if (a.getClass() != b.getClass()) {
      return false;
    }
    if (a instanceof LinkedHashMap<?, ?> m) {
      Map<?, ?> other = (Map<?, ?>) b;
      return same(new ArrayList<>(m.keySet()), new ArrayList<>(other.keySet()))
          && same(new ArrayList<>(m.values()), new ArrayList<>(other.values()));
    }
    if (a instanceof ArrayList<?> l) {
      List<?> other = (List<?>) b;
      boolean out = l.size() == other.size();
      for (int i = 0; out && i < l.size(); i++) {
        out = same(l.get(i), other.get(i));
      }
      return out;
    }
    return (a instanceof String || a instanceof Long || a instanceof Double || a instanceof Boolean)
        && a.equals(b);
  }

  private static long size(CacheSnapshot snap) {
    long size = null == snap.text ? 0 : snap.text.length();
    return snap.valued ? size + Struct.jsonify(snap.data, Map.of("indent", 0)).length() : size;
  }

  // replay builds a fresh transport-shaped response. Its body is the text the
  // transport read, or bytes when it read none, so a replay offers no text the
  // original did not.
  private Map<String, Object> replay(CacheSnapshot snap, Object data) {
    Map<String, Object> headers = new LinkedHashMap<>(snap.headers);
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("status", snap.status);
    out.put("statusText", snap.statusText);
    // Where the answer came from, which the cost feature checks before it reads a price.
    if (null != snap.url) {
      out.put("url", snap.url);
    }
    out.put("body", snap.empty ? null
        : null == snap.text ? Transfer.STAND_IN : snap.text);
    out.put("json", (Supplier<Object>) () -> data);
    out.put("headers", headers);
    return out;
  }

  // put and drop run under the lock. The oldest entries go first.
  private void put(String key, CacheEntry entry) {
    drop(key);
    int max = FeatureOptions.foptInt(this.options, "max", 256);
    while (!this.store.isEmpty()
        && (max <= this.store.size() || sizeMax() < this.size + entry.size)) {
      drop(this.store.keySet().iterator().next());
    }
    this.store.put(key, entry);
    this.size += entry.size;
  }

  private void drop(String key) {
    CacheEntry entry = this.store.remove(key);
    if (null != entry) {
      this.size -= entry.size;
    }
  }

  // No text where the store may hold no entry.
  private long sizeMax() {
    if (FeatureOptions.foptInt(this.options, "max", 256) < 1) {
      return -1;
    }
    return (long) FeatureOptions.foptNum(FeatureOptions.foptMap(this.options, "size"), "max", 33554432);
  }
}
