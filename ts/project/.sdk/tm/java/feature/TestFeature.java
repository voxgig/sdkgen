package JAVAPACKAGE.feature;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ThreadLocalRandom;
import java.util.function.Supplier;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.Operation;
import JAVAPACKAGE.core.ParamDef;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.Param;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.struct.Struct;

/**
 * In-memory mock transport for offline testing. Serves entity fixtures
 * (options.entity) through the normal pipeline, and optionally simulates
 * network conditions via the `net` block (latency, failures, outages) —
 * mirroring the ts test feature exactly.
 */
@SuppressWarnings({"unchecked"})
public class TestFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;
  // Requests at once share the records and the call count, under the lock.
  private final Object lock = new Object();
  private int netcalls = 0;

  // A slot's bytes, beside the record store and never in it.
  private static final class StoredSlot {
    final byte[] data;
    final String type;
    String etag;
    String digest;
    // Seeded with no type: answered as the type its operation declares.
    boolean untyped;

    StoredSlot(byte[] data, String type, String digest) {
      this.data = data;
      this.type = type;
      this.digest = digest;
    }
  }

  private final Map<String, StoredSlot> bytes = new java.util.concurrent.ConcurrentHashMap<>();

  // How many path segments a point has, and whether its path ends in a
  // parameter — the rule makePoint uses to tell the entity's own route from a
  // cross-reference that also returns it.
  @SuppressWarnings("unchecked")
  // The record the mock keeps: the request data without `$body`, which only the
  // wire carries, and `$action`. What the path names is the text it has there.
  private static Map<String, Object> record(Context ctx) {
    if (ctx.reqdata == null) {
      return null;
    }
    Map<String, Object> out = new LinkedHashMap<>((Map<String, Object>) Plain.bodyForm(ctx.reqdata));
    for (ParamDef param : ParamDef.list(ctx.point)) {
      out.computeIfPresent(param.name(), (name, held) -> Plain.sentForm(ctx.reqdata.get(name)));
    }
    out.remove("$body");
    out.remove("$action");
    return out;
  }

  // The entity's declared identity field (`entity.id.field`), where it names
  // one other than the `id` every record already carries.
  private static String declaredIdField(Object config, String entityName) {
    Object field = Struct.getpath(config, List.of("entity", entityName == null ? "" : entityName, "id", "field"));
    return field instanceof String && !"".equals(field) && !"id".equals(field) ? (String) field : null;
  }

  // The keys besides `id` a record is found by: declared field, then route
  // parameter.
  private static List<String> ownIdFields(Object config, String entityName) {
    List<String> out = new ArrayList<>();
    for (String field : new String[] {declaredIdField(config, entityName), routeIdField(config, entityName)}) {
      if (field != null && !"id".equals(field) && !out.contains(field)) {
        out.add(field);
      }
    }
    return out;
  }

  // The names of a route's path parameters, in order.
  private static List<String> pathParams(Object point) {
    List<String> names = new ArrayList<>();
    Object parts = Struct.getprop(point, "parts", null);
    for (Object part : parts instanceof List ? (List<Object>) parts : List.of()) {
      names.addAll(Param.pathNames(part));
    }
    return names;
  }

  // The parameter each part of a path starts with, where it starts with one.
  private static List<String> leadParams(Object point) {
    List<String> names = new ArrayList<>();
    Object parts = Struct.getprop(point, "parts", null);
    for (Object part : parts instanceof List ? (List<Object>) parts : List.of()) {
      if (String.valueOf(part).startsWith("{")) {
        Param.pathNames(part).stream().limit(1).forEach(names::add);
      }
    }
    return names;
  }

  // Merges what a call gives into a stored record. A list takes the stored one's
  // place, where struct's merge joins the two item by item.
  private static Object takeOver(Object held, Object given) {
    clearLists(held, given);
    return Struct.merge(Struct.jt(held, given));
  }

  private static void clearLists(Object held, Object given) {
    for (Map.Entry<String, Object> item : ((Map<String, Object>) given).entrySet()) {
      Object old = Struct.getprop(held, item.getKey(), null);
      if (item.getValue() instanceof List && old instanceof List) {
        Struct.setprop(held, item.getKey(), new ArrayList<>());
      }
      else if (item.getValue() instanceof Map && old instanceof Map) {
        clearLists(old, item.getValue());
      }
    }
  }

  private static Object actionOf(Object point) {
    return Struct.getprop(Struct.getprop(point, "select", null), "$action", null);
  }

  // The entity's own endpoint, not a cross-reference from another resource
  // that also returns it, by the rule makePoint falls back to: one that no
  // action names, then a terminal `{id}`, which marks a record route, then the
  // shallower path.
  private static Object ownPoint(Object points) {
    List<Object> all = points instanceof List ? (List<Object>) points : List.of();
    List<Object> plain = all.stream().filter((pt) -> actionOf(pt) == null).toList();
    Object best = null;
    for (Object pt : plain.isEmpty() ? all : plain) {
      if (best == null || (pointTerminalParam(pt) != pointTerminalParam(best) ? pointTerminalParam(pt)
          : pointPartsLen(pt) < pointPartsLen(best))) {
        best = pt;
      }
    }
    return best;
  }

  // The parameter the entity's own route ends in, else the one query parameter
  // it requires. A route that ends in a literal gives its last parameter, where
  // no operation has a better answer.
  private static String routeIdField(Object config, String entityName) {
    String fallback = null;
    for (String opname : new String[] {"load", "remove", "update", "patch"}) {
      Object best = ownPoint(Struct.getpath(config,
          List.of("entity", entityName == null ? "" : entityName, "op", opname, "points")));
      if (best == null) {
        continue;
      }
      List<String> names = leadParams(best);
      if (pointTerminalParam(best) && !names.isEmpty()) {
        return names.get(names.size() - 1);
      }
      Object query = Struct.getpath(best, List.of("args", "query"));
      List<Object> reqd = new ArrayList<>();
      for (Object arg : query instanceof List ? (List<Object>) query : List.of()) {
        if (Boolean.TRUE.equals(Struct.getprop(arg, "reqd", null))) {
          reqd.add(Struct.getprop(arg, "name", null));
        }
      }
      if (reqd.size() == 1) {
        return String.valueOf(reqd.get(0));
      }
      if (fallback == null && !names.isEmpty()) {
        fallback = names.get(names.size() - 1);
      }
    }
    return fallback == null ? "id" : fallback;
  }

  private static final java.util.regex.Pattern ITEM_ENVELOPE_RE =
      java.util.regex.Pattern.compile("^`\\.([^.`$]+)`$");

  // The key a list's response transform
  // ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
  private static String itemEnvelopeKey(Object restf) {
    if (!(restf instanceof List) || 3 != ((List<?>) restf).size()) {
      return null;
    }
    List<?> spec = (List<?>) restf;
    if (!"`$EACH`".equals(spec.get(0)) || !"body".equals(spec.get(1)) || !(spec.get(2) instanceof Map)) {
      return null;
    }
    Object merge = ((Map<?, ?>) spec.get(2)).get("`$MERGE`");
    if (!(merge instanceof String)) {
      return null;
    }
    java.util.regex.Matcher m = ITEM_ENVELOPE_RE.matcher((String) merge);
    return m.matches() ? m.group(1) : null;
  }

  private static int pointPartsLen(Object point) {
    Object parts = Struct.getprop(point, "parts");
    return parts instanceof List ? ((List<Object>) parts).size() : 0;
  }

  @SuppressWarnings("unchecked")
  private static boolean pointTerminalParam(Object point) {
    Object parts = Struct.getprop(point, "parts");
    if (!(parts instanceof List)) {
      return false;
    }
    List<Object> list = (List<Object>) parts;
    if (list.isEmpty()) {
      return false;
    }
    Object last = list.get(list.size() - 1);
    return last instanceof String && ((String) last).startsWith("{");
  }

  public TestFeature() {
    super("test", "0.0.1", true);
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.options = options;
    this.bytes.clear();
    seedSlots(Struct.getprop(options, "binary"));

    final Map<String, Object> entity =
        Helpers.toMapAny(Struct.getprop(options, "entity"));

    this.client.mode = "test";

    // Ensure entity ids are correct.
    Struct.walk(entity, (key, val, parent, path) -> {
      if (path != null && path.size() == 2 && val instanceof Map && key != null) {
        Map<String, Object> rec = (Map<String, Object>) val;
        rec.put("id", key);
        String declared = declaredIdField(ctx.config, path.get(0));
        for (String idField : ownIdFields(ctx.config, path.get(0))) {
          // A seed that says what its route's parameter holds keeps it.
          if (idField.equals(declared) || rec.get(idField) == null) {
            rec.put(idField, key);
          }
        }
      }
      return val;
    });

    final Map<String, Object> entities = entity == null ? new LinkedHashMap<>() : entity;
    if (entity == null) {
      options.put("entity", entities);
    }

    Utility.FetcherFn testFetcher = (fctx, fullurl, fetchdef) -> {
      Object out;
      synchronized (this.lock) {
        out = this.serve(fctx, entities, fetchdef, null);
      }
      if (out != null) {
        return out;
      }
      // A body is read only for a record that is there, and outside the lock,
      // as its source can make a request of its own; the answer then looks the
      // record up again.
      byte[] body = bodyBytes(fetchdef == null ? null : fetchdef.get("body"));
      synchronized (this.lock) {
        return this.serve(fctx, entities, fetchdef, body);
      }
    };

    // Optional network behaviour simulation over the mock transport. Enable
    // per test via `testSDK({"net": ...}, null)`. When `net` is absent the
    // mock behaves exactly as before (no wrapping), so existing generated
    // tests are unaffected.
    Map<String, Object> net = Helpers.toMapAny(Struct.getprop(options, "net"));
    if (net == null) {
      ctx.utility.fetcher = testFetcher;
    }
    else {
      ctx.utility.fetcher = makeNetsim(net, testFetcher);
    }
  }

  // THE MOCK HAS TO AGREE WITH THE MODEL.
  //
  // A point carrying `transform.res: `body.item`` describes an API that
  // answers {"item": {...}}, and the response transform unwraps that key on
  // the way back. Handing back the bare payload means the transform unwraps a
  // property that is not there and the caller gets nothing — a mock that only
  // ever simulates APIs whose responses happen to be unwrapped.
  //
  // Mirrors the go/ts/lua/php mocks, which already wrap.
  private Object envelope(Context ctx, Object data) {
    if (null == data || null == ctx || null == ctx.point) {
      return data;
    }
    Object tm = Struct.getprop(ctx.point, "transform");
    Object restf = Struct.getprop(tm, "res");
    String key = itemEnvelopeKey(restf);
    if (null != key && data instanceof List) {
      List<Object> items = new ArrayList<>();
      for (Object item : (List<?>) data) {
        Map<String, Object> wrapped = new LinkedHashMap<>();
        wrapped.put(key, item);
        items.add(wrapped);
      }
      return items;
    }
    if (!(restf instanceof String)) {
      return data;
    }
    String spec = (String) restf;
    // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
    // GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
    if (!spec.startsWith("`body.") || !spec.endsWith("`") || spec.length() < 8) {
      return data;
    }
    String inner = spec.substring(6, spec.length() - 1);
    if (inner.isEmpty()) {
      return data;
    }
    String[] segs = inner.split("\\.", -1);
    Object out = data;
    for (int i = segs.length - 1; 0 <= i; i--) {
      Map<String, Object> wrapped = new LinkedHashMap<>();
      wrapped.put(segs[i], out);
      out = wrapped;
    }
    return out;
  }

  private Map<String, Object> respond(Context ctx, int status, Object data, Map<String, Object> extra) {
    Object payload = envelope(ctx, data);
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("status", status);
    out.put("statusText", "OK");
    out.put("json", (Supplier<Object>) () -> payload);
    // Bytes, not text: the mock offers no text.
    out.put("body", "not-used".getBytes(StandardCharsets.UTF_8));
    if (extra != null) {
      out.putAll(extra);
    }
    return out;
  }

  private Map<String, Object> extra(String key, Object val) {
    Map<String, Object> out = new LinkedHashMap<>();
    out.put(key, val);
    return out;
  }

  // Answers null where it needs the request's body and was not given it.
  private Object serve(Context ctx, Map<String, Object> entity, Map<String, Object> fetchdef,
      byte[] body) {
    Operation op = ctx.op;
    // A record created for an entity nothing seeded is kept for the next call.
    Map<String, Object> entmap = Helpers.toMapAny(Struct.getprop(entity, op.entity));
    if (entmap == null) {
      entmap = new LinkedHashMap<>();
      entity.put(op.entity, entmap);
    }

    String slotkind = slotKind(ctx.config, op.entity, ctx.point, op.name);
    if ("read".equals(slotkind) || "write".equals(slotkind)) {
      return slotAnswer(ctx, op, entmap, fetchdef, slotkind, body);
    }

    if ("load".equals(op.name)) {
      List<Object> found = matching(ctx, op, entmap, ctx.reqmatch);
      Object ent = Struct.getelem(found, 0, null);
      if (ent == null) {
        return respond(ctx, 404, null, extra("statusText", "Not found"));
      }
      Struct.delprop(ent, "$KEY");
      Object out = Struct.clone(ent);
      return respond(ctx, 200, out, null);
    }
    else if ("list".equals(op.name)) {
      List<Object> found = matching(ctx, op, entmap, ctx.reqmatch);
      if (found == null) {
        return respond(ctx, 404, null, extra("statusText", "Not found"));
      }
      for (Object item : found) {
        Struct.delprop(item, "$KEY");
      }
      Object out = Struct.clone(found);
      return respond(ctx, 200, out, null);
    }
    else if ("update".equals(op.name) || "patch".equals(op.name)) {
      List<Object> found = matching(ctx, op, entmap, record(ctx));
      Object ent = Struct.getelem(found, 0, null);
      if (ent == null) {
        // update miss: 404, never another record
        return respond(ctx, 404, null, extra("statusText", "Not found"));
      }
      if ("parts".equals(slotkind) && body == null) {
        return null;
      }
      if (ent instanceof Map && ctx.reqdata != null) {
        takeOver(ent, record(ctx));
      }
      Struct.delprop(ent, "$KEY");
      Object out = Struct.clone(ent);
      if ("parts".equals(slotkind)) {
        return partsAnswer(ctx, op.entity, Struct.getprop(ent, "id", null), fetchdef,
            respond(ctx, 200, out, null), body);
      }
      return respond(ctx, 200, out, null);
    }
    else if ("remove".equals(op.name)) {
      List<Object> found = matching(ctx, op, entmap, ctx.reqmatch);
      Object ent = Struct.getelem(found, 0, null);
      // Remove only the first matched entity. If nothing matches,
      // succeed as a no-op rather than erroring. An action has an endpoint
      // of its own, which leaves the record.
      if (ent instanceof Map && null == actionOf(ctx.point)) {
        Object id = Struct.getprop(ent, "id", null);
        Struct.delprop(entmap, id);
      }
      return respond(ctx, 200, null, null);
    }
    else if ("create".equals(op.name)) {
      if ("parts".equals(slotkind) && body == null) {
        return null;
      }
      buildArgs(ctx, op, ctx.reqdata);
      Object id = Plain.sentForm(Param.paramValue(ctx, ctx.point, "id"));
      if (id == null) {
        ThreadLocalRandom r = ThreadLocalRandom.current();
        id = String.format("%04x%04x%04x%04x",
            r.nextInt(0x10000), r.nextInt(0x10000),
            r.nextInt(0x10000), r.nextInt(0x10000));
      }

      Object ent = Struct.clone(record(ctx));
      Object held = null == actionOf(ctx.point) ? null : Struct.getprop(entmap, id, null);
      if (held instanceof Map && ent != null) {
        ent = takeOver(held, ent);
      }
      if (ent instanceof Map) {
        Map<String, Object> entm = (Map<String, Object>) ent;
        entm.put("id", id);
        for (String idField : ownIdFields(ctx.config, op.entity)) {
          if (entm.get(idField) == null) {
            entm.put(idField, id);
          }
        }
        Struct.setprop(entmap, id, entm);
        Struct.delprop(entm, "$KEY");
        Object out = Struct.clone(entm);
        if ("parts".equals(slotkind)) {
          return partsAnswer(ctx, op.entity, id, fetchdef, respond(ctx, 200, out, null), body);
        }
        return respond(ctx, 200, out, null);
      }
      return respond(ctx, 200, ent, null);
    }

    return respond(ctx, 404, null, extra("statusText", "Unknown operation"));
  }

  // What a point moves: bytes out of a slot, bytes into one, or a multipart
  // body whose binary fields each fill a slot. An unnamed raw binary write is
  // a slot's only beside an unnamed read; otherwise it is the operation's body.
  private static String slotKind(Object config, String entityName, Object point, String opname) {
    boolean writes = "create".equals(opname) || "update".equals(opname) || "patch".equals(opname);
    Object res = Struct.getprop(point, "response", null);
    Object body = Struct.getprop(point, "body", null);
    if ("load".equals(opname) && "raw".equals(Struct.getprop(res, "kind", null))
        && Boolean.TRUE.equals(Struct.getprop(res, "binary", null))) {
      return "read";
    }
    if (writes && "raw".equals(Struct.getprop(body, "kind", null))
        && Boolean.TRUE.equals(Struct.getprop(body, "binary", null))) {
      return null != actionOf(point) || unnamedRead(config, entityName) ? "write" : null;
    }
    Object fields = Struct.getprop(body, "fields", null);
    if (writes && "multipart".equals(Struct.getprop(body, "kind", null)) && fields instanceof List
        && ((List<Object>) fields).stream()
            .anyMatch((f) -> Boolean.TRUE.equals(Struct.getprop(f, "binary", null)))) {
      return "parts";
    }
    return null;
  }

  private static boolean unnamedRead(Object config, String entityName) {
    Object points = Struct.getpath(config,
        List.of("entity", entityName == null ? "" : entityName, "op", "load", "points"));
    for (Object point : points instanceof List ? (List<Object>) points : List.of()) {
      Object res = Struct.getprop(point, "response", null);
      if ("raw".equals(Struct.getprop(res, "kind", null))
          && Boolean.TRUE.equals(Struct.getprop(res, "binary", null))
          && null == actionOf(point)) {
        return true;
      }
    }
    return false;
  }

  private static String slotKey(Object entity, Object id, String slot) {
    return entity + "\u0000" + id + "\u0000" + slot;
  }

  private static byte[] seedBytes(Object value) {
    if (value instanceof String) {
      return ((String) value).getBytes(java.nio.charset.StandardCharsets.UTF_8);
    }
    if (value instanceof byte[]) {
      return ((byte[]) value).clone();
    }
    if (value instanceof List) {
      List<Object> list = (List<Object>) value;
      byte[] out = new byte[list.size()];
      for (int i = 0; i < out.length; i++) {
        out[i] = (byte) ((Number) list.get(i)).intValue();
      }
      return out;
    }
    return new byte[0];
  }

  // The whole request body as bytes, copied: the caller keeps its own buffer.
  private static byte[] bodyBytes(Object body) {
    if (body instanceof java.io.InputStream) {
      try (java.io.InputStream in = (java.io.InputStream) body) {
        return in.readAllBytes();
      }
      catch (java.io.IOException e) {
        throw new java.io.UncheckedIOException(e);
      }
    }
    if (body == null) {
      return new byte[0];
    }
    return seedBytes(body instanceof byte[] || body instanceof String ? body : String.valueOf(body));
  }

  // `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`, where
  // content is a string (its UTF-8), bytes, or a list of byte values. The
  // entity's unnamed slot is seeded as `$body`. A seeded digest is answered
  // as given, so a test can serve one that does not match.
  public void seedSlots(Object seeds) {
    if (!(seeds instanceof Map)) {
      return;
    }
    for (Map.Entry<String, Object> ent : ((Map<String, Object>) seeds).entrySet()) {
      if (!(ent.getValue() instanceof Map)) {
        continue;
      }
      for (Map.Entry<String, Object> rec : ((Map<String, Object>) ent.getValue()).entrySet()) {
        if (!(rec.getValue() instanceof Map)) {
          continue;
        }
        for (Map.Entry<String, Object> slot : ((Map<String, Object>) rec.getValue()).entrySet()) {
          Object seed = slot.getValue();
          Map<String, Object> plain = seed instanceof Map ? (Map<String, Object>) seed : null;
          Object type = plain == null ? null : plain.get("type");
          Object digest = plain == null ? null : plain.get("digest");
          StoredSlot stored = new StoredSlot(seedBytes(plain == null ? seed : plain.get("data")),
              type instanceof String ? (String) type : "application/octet-stream",
              digest instanceof String ? (String) digest : null);
          stored.untyped = !(type instanceof String);
          this.bytes.put(slotKey(ent.getKey(), rec.getKey(),
              "$body".equals(slot.getKey()) ? "" : slot.getKey()), stored);
        }
      }
    }
  }

  // Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
  public Map<String, Object> slots() {
    Map<String, Object> out = new LinkedHashMap<>();
    for (Map.Entry<String, StoredSlot> e : new java.util.TreeMap<>(this.bytes).entrySet()) {
      String[] key = e.getKey().split("\u0000", -1);
      Map<String, Object> ent = (Map<String, Object>) out.computeIfAbsent(key[0],
          (k) -> new LinkedHashMap<String, Object>());
      Map<String, Object> rec = (Map<String, Object>) ent.computeIfAbsent(key[1],
          (k) -> new LinkedHashMap<String, Object>());
      rec.put(key[2], describe(tagged(e.getValue())));
    }
    return out;
  }

  private static Map<String, Object> describe(StoredSlot stored) {
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("size", stored.data.length);
    out.put("type", stored.type);
    out.put("etag", stored.etag);
    return out;
  }

  private static byte[] sha(String algorithm, byte[] data) {
    try {
      return java.security.MessageDigest.getInstance(algorithm).digest(data);
    }
    catch (java.security.NoSuchAlgorithmException e) {
      throw new IllegalStateException(e);
    }
  }

  private static StoredSlot tagged(StoredSlot stored) {
    if (stored.etag == null) {
      byte[] sum = sha("SHA-256", stored.data);
      if (stored.digest == null) {
        stored.digest = "sha-256=:" + java.util.Base64.getEncoder().encodeToString(sum) + ":";
      }
      stored.etag = "\"" + java.util.HexFormat.of().formatHex(sum, 0, 16) + "\"";
    }
    return stored;
  }

  // An upload's Repr-Digest in SHA-256 or SHA-512, where it sends one, must
  // match what arrived.
  private static boolean digestHolds(String header, byte[] data) {
    for (String[] alg : new String[][] {{"sha-256", "SHA-256"}, {"sha-512", "SHA-512"}}) {
      java.util.regex.Matcher m = java.util.regex.Pattern.compile(
          "(?:^|,)\\s*" + alg[0] + "\\s*=\\s*:([^:]*):", java.util.regex.Pattern.CASE_INSENSITIVE)
          .matcher(header);
      if (m.find()) {
        return m.group(1).equals(java.util.Base64.getEncoder().encodeToString(sha(alg[1], data)));
      }
    }
    return true;
  }

  private static String header(Map<String, Object> fetchdef, String name) {
    Object headers = fetchdef == null ? null : fetchdef.get("headers");
    if (headers instanceof Map) {
      for (Map.Entry<?, ?> h : ((Map<?, ?>) headers).entrySet()) {
        if (name.equalsIgnoreCase(String.valueOf(h.getKey()))) {
          return String.valueOf(h.getValue()).trim();
        }
      }
    }
    return "";
  }

  private static List<String> etagList(String header) {
    List<String> out = new ArrayList<>();
    for (String tag : header.split(",")) {
      if (!tag.trim().isEmpty()) {
        out.add(tag.trim());
      }
    }
    return out;
  }

  // The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), or 0.
  private static int precondition(StoredSlot stored, Map<String, Object> fetchdef, boolean read) {
    String ifMatch = header(fetchdef, "if-match");
    if (!ifMatch.isEmpty() && (stored == null
        || (!"*".equals(ifMatch) && !etagList(ifMatch).contains(stored.etag)))) {
      return 412;
    }
    String ifNone = header(fetchdef, "if-none-match");
    if (!ifNone.isEmpty() && stored != null && ("*".equals(ifNone)
        || etagList(ifNone).stream().anyMatch((tag) -> tag.replaceFirst("^W/", "")
            .equals(stored.etag.replaceFirst("^W/", ""))))) {
      return read ? 304 : 412;
    }
    return 0;
  }

  // One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`: { start, end }, an
  // empty array where none is satisfiable, or null to answer the whole.
  private static long[] rangeOf(String header, long size) {
    java.util.regex.Matcher m = java.util.regex.Pattern.compile(
        "^\\s*bytes\\s*=\\s*(\\d*)\\s*-\\s*(\\d*)\\s*$", java.util.regex.Pattern.CASE_INSENSITIVE)
        .matcher(header);
    if (!m.matches() || (m.group(1).isEmpty() && m.group(2).isEmpty())) {
      return null;
    }
    if (m.group(1).isEmpty()) {
      long last = Long.parseLong(m.group(2));
      return 0 == last || 0 == size ? new long[0] : new long[] {Math.max(0, size - last), size - 1};
    }
    long start = Long.parseLong(m.group(1));
    long end = m.group(2).isEmpty() ? size - 1 : Long.parseLong(m.group(2));
    if (size <= start) {
      return new long[0];
    }
    return end < start ? null : new long[] {start, Math.min(end, size - 1)};
  }

  // An answer of bytes, a stream as a transport that streams gives one.
  private static Map<String, Object> bytesAnswer(int status, String statusText,
      Map<String, Object> headers, byte[] data) {
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("status", status);
    out.put("statusText", statusText);
    out.put("headers", headers);
    if (data != null) {
      java.io.InputStream stream = new java.io.ByteArrayInputStream(data);
      out.put("body", stream);
      out.put("stream", stream);
    }
    return out;
  }

  // The record a slot point names by its path parameters. A point with none
  // names the entity's one record: the first by key, where more are held.
  private Object slotRecord(Context ctx, Operation op, Map<String, Object> entmap) {
    Map<String, Object> args = new LinkedHashMap<>();
    for (String name : pathParams(ctx.point)) {
      args.put(name, Param.paramValue(ctx, ctx.point, name));
    }
    Object ent;
    if (args.isEmpty()) {
      List<String> keys = Struct.keysof(entmap);
      ent = keys.isEmpty() ? null : entmap.get(keys.get(0));
    } else {
      ent = Struct.getelem(matching(ctx, op, entmap, args), 0, null);
    }
    if (ent != null) {
      Struct.delprop(ent, "$KEY");
    }
    return ent;
  }

  private Object slotAnswer(Context ctx, Operation op, Map<String, Object> entmap,
      Map<String, Object> fetchdef, String way, byte[] data) {
    Object ent = slotRecord(ctx, op, entmap);
    if (ent == null) {
      return respond(ctx, 404, null, extra("statusText", "Not found"));
    }
    Object action = Struct.getpath(ctx.point, List.of("select", "$action"));
    String slot = action instanceof String ? (String) action : "";
    String key = slotKey(op.entity, Struct.getprop(ent, "id", null), slot);
    StoredSlot stored = this.bytes.get(key);
    if (stored != null) {
      tagged(stored);
    }

    if ("write".equals(way)) {
      if (data == null) {
        return null;
      }
      if (0 != precondition(stored, fetchdef, false)) {
        return respond(ctx, 412, null, extra("statusText", "Precondition Failed"));
      }
      if (!digestHolds(header(fetchdef, "repr-digest"), data)) {
        return respond(ctx, 400, null, extra("statusText", "Digest Mismatch"));
      }
      String type = header(fetchdef, "content-type");
      stored = tagged(new StoredSlot(data, type.isEmpty() ? "application/octet-stream" : type,
          null));
      this.bytes.put(key, stored);
      explainSlot(ctx, stored);
      return respond(ctx, 200, Struct.clone(ent), extra("headers",
          new LinkedHashMap<>(Map.of("etag", stored.etag))));
    }

    if (stored == null) {
      return respond(ctx, 404, null, extra("statusText", "Not found"));
    }
    explainSlot(ctx, stored);

    long size = stored.data.length;
    Map<String, Object> tags = new LinkedHashMap<>();
    tags.put("etag", stored.etag);
    tags.put("accept-ranges", "bytes");
    tags.put("repr-digest", stored.digest);

    int failed = precondition(stored, fetchdef, true);
    if (412 == failed) {
      return bytesAnswer(412, "Precondition Failed", new LinkedHashMap<>(), null);
    }
    if (304 == failed) {
      return bytesAnswer(304, "Not Modified", new LinkedHashMap<>(Map.of("etag", stored.etag)),
          null);
    }

    String ifRange = header(fetchdef, "if-range");
    long[] range = ifRange.isEmpty() || ifRange.equals(stored.etag)
        ? rangeOf(header(fetchdef, "range"), size) : null;
    if (range != null && 0 == range.length) {
      return bytesAnswer(416, "Range Not Satisfiable",
          new LinkedHashMap<>(Map.of("content-range", "bytes */" + size)), null);
    }
    Map<String, Object> headers = new LinkedHashMap<>(tags);
    // A type that the read does not declare gives way to the one that it does.
    Object media = Struct.getpath(ctx.point, List.of("response", "media"));
    boolean undeclared = stored.untyped
        || !Transfer.declaredType(ctx.point, Transfer.essence(stored.type));
    headers.put("content-type", undeclared && media instanceof String
        ? (String) media : stored.type);
    if (range != null) {
      headers.put("content-length", String.valueOf(range[1] - range[0] + 1));
      headers.put("content-range", "bytes " + range[0] + "-" + range[1] + "/" + size);
      return bytesAnswer(206, "Partial Content", headers,
          java.util.Arrays.copyOfRange(stored.data, (int) range[0], (int) range[1] + 1));
    }
    headers.put("content-length", String.valueOf(size));
    return bytesAnswer(200, "OK", headers, stored.data.clone());
  }

  // A multipart write fills a slot per binary field, named for the field.
  private Object partsAnswer(Context ctx, Object entity, Object id, Map<String, Object> fetchdef,
      Object answer, byte[] body) {
    List<String> binary = new ArrayList<>();
    Object fields = Struct.getpath(ctx.point, List.of("body", "fields"));
    for (Object f : fields instanceof List ? (List<Object>) fields : List.of()) {
      if (Boolean.TRUE.equals(Struct.getprop(f, "binary", null))) {
        binary.add(String.valueOf(Struct.getprop(f, "name", null)));
      }
    }
    java.util.regex.Matcher b = java.util.regex.Pattern.compile("boundary=(?:\"([^\"]+)\"|([^;\\s]+))",
        java.util.regex.Pattern.CASE_INSENSITIVE).matcher(header(fetchdef, "content-type"));
    if (!b.find()) {
      return respond(ctx, 400, null, extra("statusText", "Bad Request"));
    }
    String delim = "--" + (b.group(1) != null ? b.group(1) : b.group(2));
    String text = new String(body, java.nio.charset.StandardCharsets.ISO_8859_1);
    int at = text.indexOf(delim);
    while (0 <= at) {
      int start = at + delim.length();
      if (text.startsWith("--", start)) {
        return answer;
      }
      int next = text.indexOf("\r\n" + delim, start);
      if (next < 0) {
        break;
      }
      String part = text.substring(start + 2, next);
      int split = part.indexOf("\r\n\r\n");
      if (split < 0) {
        break;
      }
      String head = part.substring(0, split);
      java.util.regex.Matcher name = java.util.regex.Pattern.compile(
          "^content-disposition:[^\r\n]*;\\s*name=\"([^\"]*)\"",
          java.util.regex.Pattern.CASE_INSENSITIVE | java.util.regex.Pattern.MULTILINE).matcher(head);
      if (name.find() && binary.contains(name.group(1))) {
        java.util.regex.Matcher ctype = java.util.regex.Pattern.compile(
            "^content-type:\\s*([^\r\n]*)$",
            java.util.regex.Pattern.CASE_INSENSITIVE | java.util.regex.Pattern.MULTILINE).matcher(head);
        int from = start + 2 + split + 4;
        this.bytes.put(slotKey(entity, id, name.group(1)), tagged(new StoredSlot(
            java.util.Arrays.copyOfRange(body, from, next),
            ctype.find() ? ctype.group(1).trim() : "application/octet-stream", null)));
      }
      at = next + 2;
    }
    return respond(ctx, 400, null, extra("statusText", "Bad Request"));
  }

  private static void explainSlot(Context ctx, StoredSlot stored) {
    if (ctx.ctrl != null && ctx.ctrl.explain != null) {
      Map<String, Object> test = ctx.ctrl.explain.get("test") instanceof Map
          ? new LinkedHashMap<>((Map<String, Object>) ctx.ctrl.explain.get("test"))
          : new LinkedHashMap<>();
      test.put("slot", describe(stored));
      ctx.ctrl.explain.put("test", test);
    }
  }

  // makeNetsim wraps a transport with simulated network conditions: latency
  // (fixed or {min,max}), a budget of first-N failures (`failTimes` ->
  // `failStatus`), first-N connection errors (`errorTimes`), or a hard
  // `offline` outage. Counter-driven, so simulations are deterministic
  // across a test.
  private Utility.FetcherFn makeNetsim(Map<String, Object> net, Utility.FetcherFn inner) {
    this.netcalls = 0;
    Transfer.Faults faults = Transfer.bodyFaults(net.get("body"),
        (ms) -> FeatureOptions.fwait(net, null, ms));

    return (ctx, url, fetchdef) -> {
      int call;
      synchronized (this.lock) {
        this.netcalls++;
        call = this.netcalls;
      }

      if (FeatureOptions.foptBool(net, "offline", false)) {
        netSleep(ctx, fetchdef, net, pickLatency(net));
        throw ctx.makeError("netsim_offline",
            "Simulated network offline (URL was: \"" + url + "\")");
      }
      if (call <= FeatureOptions.foptInt(net, "errorTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net));
        throw ctx.makeError("netsim_conn",
            "Simulated connection error (call " + call + ")");
      }
      if (call <= FeatureOptions.foptInt(net, "failTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net));
        int status = FeatureOptions.foptInt(net, "failStatus", 503);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("status", status);
        out.put("statusText", "Simulated Failure");
        out.put("body", "not-used".getBytes(StandardCharsets.UTF_8));
        out.put("json", (Supplier<Object>) () -> null);
        out.put("headers", new LinkedHashMap<String, Object>());
        return out;
      }
      netSleep(ctx, fetchdef, net, pickLatency(net));
      return faults.apply(ctx, inner.fetch(ctx, url, fetchdef), fetchdef);
    };
  }

  private int pickLatency(Map<String, Object> net) {
    Object l = net.get("latency");
    if (l == null) {
      return 0;
    }
    if (l instanceof Map) {
      Map<String, Object> lm = (Map<String, Object>) l;
      int min = FeatureOptions.foptInt(lm, "min", 0);
      int max = FeatureOptions.foptInt(lm, "max", min);
      if (max <= min) {
        return min;
      }
      return min + ((max - min) >> 1);
    }
    int fixed = FeatureOptions.foptInt(net, "latency", 0);
    return fixed < 0 ? 0 : fixed;
  }

  private void netSleep(Context ctx, Map<String, Object> fetchdef, Map<String, Object> net, int ms) {
    if (FeatureOptions.fwait(net, fetchdef, ms)) {
      throw ctx.makeError("request_aborted", "request aborted");
    }
  }

  private static boolean held(Map<String, Object> src, String key) {
    Object v = src == null ? null : Struct.getprop(src, key, null);
    return v != null && !"__UNDEFINED__".equals(v);
  }

  // The stored records a call means. The route it took may ask for more than
  // the one buildArgs reads, or take it from the entity. Most seeds name no
  // parent, so that rules out only a record that holds another value.
  private List<Object> matching(Context ctx, Operation op, Map<String, Object> entmap,
      Map<String, Object> args) {
    List<Object> found = Struct.select(entmap, buildArgs(ctx, op, args));
    if (ctx.point == null || found == null || null != actionOf(ctx.point)) {
      return found;
    }

    Map<String, String> needs = new LinkedHashMap<>();
    for (String kind : List.of("params", "query")) {
      Object given = Struct.getpath(ctx.point, List.of("args", kind));
      for (Object arg : given instanceof List ? (List<Object>) given : List.of()) {
        String name = String.valueOf(Struct.getprop(arg, "name", null));
        Object val = "query".equals(kind) ? Struct.getprop(args, name, null)
            : Param.paramValue(ctx, ctx.point, name);
        if (Boolean.TRUE.equals(Struct.getprop(arg, "reqd", null)) && !"id".equals(name) && val != null) {
          needs.put(name, Plain.wireText(val));
        }
      }
    }

    Object idfrom = Struct.getpath(ctx.config, List.of("entity", op.entity, "id", "from"));
    List<Object> out = new ArrayList<>();
    for (Object ent : found) {
      if (needs.entrySet().stream().noneMatch((need) ->
          holdsOther(ent, need.getKey(), Struct.getprop(idfrom, need.getKey(), null), need.getValue()))) {
        out.add(ent);
      }
    }
    return out;
  }

  private static boolean holdsOther(Object ent, String name, Object from, String val) {
    List<String> held = new ArrayList<>();
    for (Object path : from instanceof String ? List.of(List.of(name), from) : List.of(List.of(name))) {
      Object one = Struct.getpath(ent, path);
      if (one != null && one != Struct.UNDEF && !Struct.isnode(one)) {
        held.add(Plain.wireText(one));
      }
    }
    return !held.isEmpty() && !held.contains(val);
  }

  // An id is compared as text: the call or the record may hold it as a number.
  private static List<Object> idForms(Object val) {
    String text = Plain.wireText(val);
    if (text.matches("[0-9]+")) {
      return Struct.jt(Struct.jm("`$LIKE`", "^" + text + "$"));
    }
    return val instanceof Number ? Struct.jt(val, text) : Struct.jt(Plain.sentForm(val));
  }

  private Object buildArgs(Context ctx, Operation op, Map<String, Object> args) {
    String opname = op.name;

    Object point = ownPoint(Struct.getpath(ctx.config,
        List.of("entity", ctx.entity == null ? "" : ctx.entity.getName(),
            "op", opname, "points")));

    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    List<String> compared = new ArrayList<>(List.of("id"));
    for (String kind : List.of("params", "query")) {
      Object given = Struct.getpath(point, List.of("args", kind));
      for (Object arg : given instanceof List ? (List<Object>) given : List.of()) {
        if (Boolean.TRUE.equals(Struct.getprop(arg, "reqd", null))) {
          compared.add(String.valueOf(Struct.getprop(arg, "name", null)));
        }
      }
    }

    List<Object> qand = Struct.jt();
    Map<String, Object> q = Struct.jm("`$AND`", qand);

    String entityName = ctx.entity == null ? "" : ctx.entity.getName();
    Object idfrom = Struct.getpath(ctx.config, List.of("entity", entityName, "id", "from"));

    List<String> names = new ArrayList<>(args == null ? List.of() : Struct.keysof(args));

    // With no id in the call, the entity's held id (or composite parts) stands in.
    if (args == null || args.get("id") == null) {
      Object parts = Struct.getpath(ctx.config, List.of("entity", entityName, "id", "parts"));
      if (!(parts instanceof List)) {
        parts = "list".equals(opname) ? List.of() : List.of("id");
      }
      for (Object part : (List<Object>) parts) {
        String pname = String.valueOf(part);
        if (!names.contains(pname) && (held(ctx.match, pname) || held(ctx.data, pname))) {
          names.add(pname);
        }
      }
    }

    for (String key : names) {
      if (compared.contains(key)) {
        Object v = Param.paramValue(ctx, ctx.point, key);
        Object ka = Struct.getprop(op.alias, key);

        Object kf = Struct.getprop(idfrom, key);

        List<Object> qor = Struct.jt();
        for (Object form : idForms(v)) {
          qor.add(Struct.jm(key, form));
          if (ka instanceof String) {
            qor.add(Struct.jm((String) ka, form));
          }

          // An alternative, never a replacement: a seed keeping the parameter
          // flat is still found.
          if (kf instanceof String && !key.equals(kf)) {
            Object nest = form;
            String[] segs = ((String) kf).split("\\.");
            for (int i = segs.length - 1; 0 <= i; i--) {
              nest = Struct.jm(segs[i], nest);
            }
            qor.add(nest);
          }
        }

        qand.add(Struct.jm("`$OR`", qor));
      }
    }

    if (ctx.ctrl.explain != null) {
      ctx.ctrl.explain.put("test", Struct.jm("query", q));
    }

    return q;
  }
}
