package JAVAPACKAGE.sdktest;

// ProjectName SDK feature corpus test
//
// Feature behaviour, driven by the SHARED corpus.
//
// The same route PrimaryUtilityTest takes for the utilities: language-neutral
// cases in .sdk/test/test.json, executed against THIS generated SDK. The
// feature is the ordinary class, built by the generated config, installed by
// the generated constructor, and driven by a real entity operation. Not a
// miniature of the pipeline - that is what FeatureHarness does, and a
// miniature can only be as right as the miniature.
//
// Everything in a case is data. The one piece java writes for itself is
// turning scripted responses into a fetcher, through the documented
// `utility.fetcher` override.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.function.BiPredicate;
import java.util.function.Consumer;
import java.util.function.Supplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.Feature;
import JAVAPACKAGE.core.OptionEntry;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.feature.BaseFeature;
import JAVAPACKAGE.utility.Json;
import JAVAPACKAGE.utility.Option;

@SuppressWarnings({"unchecked"})
public class FeatureCorpusTest {

  // Features with a corpus section are read from the corpus itself (see
  // featureCorpus), so a project-authored section - a custom feature added
  // under .sdk/test/feature/ - runs without editing this file. An SDK
  // generated without a listed feature still skips, not fails.

  // The standard operation names, in the order the runner prefers them.
  private static final List<String> FEATURE_CORPUS_OPS =
      List.of("load", "list", "create", "update", "patch", "remove");

  /** One discovered operation: the client accessor plus the entity method. */
  private static final class Op {
    final String key;
    final Method accessor;
    final Method call;

    Op(String key, Method accessor, Method call) {
      this.key = key;
      this.accessor = accessor;
      this.call = call;
    }
  }

  private static final Op DIRECT = new Op("direct", null, null);

  private static Map<String, Object> corpus() {
    return RunnerSupport.loadTestSpec();
  }

  /**
   * A scripted transport built from a case's `res` list. Responses are
   * consumed in order and the last one repeats, so a case that does not care
   * how many attempts happen need only declare one.
   *
   * <p>Returns the shape the real fetcher returns: the parsed body behind a
   * `json` supplier and `body` as the raw string. A script that only set
   * `body` would look like an empty result, which reads as a feature defect
   * rather than a mis-shaped script. Each URL it is sent is kept in `sent`;
   * its method, headers and body in `got`; a `cut` response is one whose body
   * stops before its end.
   */
  private static Utility.FetcherFn scriptedFetcher(Object resRaw, List<String> sent,
      List<Long> sentAt, List<Map<String, Object>> got) {
    List<Object> res = resRaw instanceof List ? (List<Object>) resRaw : List.of();
    int[] n = {-1};
    return (ctx, fullurl, fetchdef) -> {
      int at;
      synchronized (n) {
        at = ++n[0];
        sent.add(fullurl);
        sentAt.add(System.nanoTime() / 1_000_000);
        Map<String, Object> seen = new LinkedHashMap<>();
        seen.put("method", fetchdef.get("method"));
        seen.put("headers", fetchdef.get("headers") instanceof Map ? fetchdef.get("headers") : Map.of());
        seen.put("body", fetchdef.get("body"));
        got.add(seen);
      }
      Map<String, Object> spec = new LinkedHashMap<>();
      if (!res.isEmpty()) {
        int i = at >= res.size() ? res.size() - 1 : at;
        Object entry = res.get(i);
        if (entry instanceof Map) {
          spec = (Map<String, Object>) entry;
        }
      }

      // A delay answers that many ms later, or fails once the request's
      // signal is done, as the SDK's own asynchronous send does.
      if (spec.get("delay") instanceof Number) {
        long until = System.nanoTime() / 1_000_000 + ((Number) spec.get("delay")).longValue();
        Object signal = fetchdef.get("signal");
        while (System.nanoTime() / 1_000_000 < until) {
          if (signal instanceof java.util.concurrent.Future && ((java.util.concurrent.Future<?>) signal).isDone()) {
            throw new java.util.concurrent.CancellationException("scripted transport cancelled");
          }
          try {
            Thread.sleep(5);
          }
          catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new RuntimeException(e);
          }
        }
      }

      if (Boolean.TRUE.equals(spec.get("throw"))) {
        throw new RuntimeException("scripted transport failure");
      }

      Object statusRaw = spec.get("status");
      int status = statusRaw instanceof Number ? ((Number) statusRaw).intValue() : 200;
      Object body = spec.get("body");
      final Object jsonBody = body == null ? new LinkedHashMap<String, Object>() : body;

      Map<String, Object> headers = new LinkedHashMap<>();
      if (spec.get("headers") instanceof Map) {
        headers.putAll((Map<String, Object>) spec.get("headers"));
      }

      Map<String, Object> out = new LinkedHashMap<>();
      out.put("status", status);
      out.put("statusText", status < 400 ? "OK" : "ERR");
      out.put("headers", headers);
      if (Boolean.TRUE.equals(spec.get("cut"))) {
        String raw = RunnerSupport.jsonStr(jsonBody);
        out.put("json", (Supplier<Object>) () -> null);
        out.put("body", raw.substring(0, raw.length() / 2));
        out.put("unreadable", true);
        return out;
      }
      out.put("json", (Supplier<Object>) () -> jsonBody);
      out.put("body", RunnerSupport.jsonStr(jsonBody));
      return out;
    };
  }

  /**
   * Build a client the way a caller would.
   *
   * <p>The plain constructor, not testSDK: the `test` feature is
   * transport: 'base' and REPLACES the transport, so a client in test mode
   * would shadow the script.
   */
  private static ProjectNameSDK buildClient(Map<String, Object> kase) {
    return buildClient(kase, new ArrayList<>(), new ArrayList<>(), new ArrayList<>());
  }

  private static ProjectNameSDK buildClient(Map<String, Object> kase, List<String> sent,
      List<Long> sentAt, List<Map<String, Object>> got) {
    // "test" is the OPTION, not the `test` FEATURE: it says "this client is
    // not live", so a REQUIRED OpenAPI server variable resolves to a
    // deterministic test-<name> instead of failing construction. It installs
    // no transport, so the scripted fetcher still stands.
    Map<String, Object> opts = new LinkedHashMap<>();
    place(opts, pathOf("test.active"), true, false);
    // A case's `options` are client options beside its features: a
    // credential, a seam, even `test` itself. A key a token became is a dotted path.
    Map<String, Object> given = new LinkedHashMap<>();
    if (kase.get("options") instanceof Map) {
      for (Map.Entry<String, Object> e : ((Map<String, Object>) kase.get("options")).entrySet()) {
        place(given, e.getKey(), e.getValue(), false);
      }
    }
    extended(given);
    opts.putAll(given);
    serverVariables(opts);
    scripted(opts, kase.get("feature"));
    Map<String, Object> utility = new LinkedHashMap<>();
    utility.put("fetcher", scriptedFetcher(kase.get("res"), sent, sentAt, got));
    place(opts, pathOf("utility"), utility, true);
    // Outside test mode each required option is set, but the one a refusal names.
    Matcher left = REQUIRED.matcher(String.valueOf(kase.get("refused")));
    return new ProjectNameSDK(RunnerSupport.filled(opts, left.find() ? left.group(1) : null));
  }

  private static final Pattern REQUIRED = Pattern.compile("the (\\S+) option is required");

  // A live client is refused without a server variable its base URL names and
  // the API leaves empty, so each one a case leaves out takes test mode's value.
  private static void serverVariables(Map<String, Object> opts) {
    if (!Boolean.FALSE.equals(valueAt(opts, pathOf("test.active")))) {
      return;
    }
    Object own = Config.sharedConfig().get("options");
    Object base = valueAt(opts, pathOf("base"));
    if (null == base) {
      base = valueAt(own, pathOf("base"));
    }
    Matcher m = Pattern.compile("\\{([A-Za-z0-9_]+)\\}")
        .matcher(base instanceof String ? (String) base : "");
    while (m.find()) {
      String path = pathOf("server.variable") + "." + m.group(1);
      Object given = valueAt(opts, path);
      Object dflt = valueAt(own, path);
      if ((null == given || "".equals(given)) && (null == dflt || "".equals(dflt))) {
        place(opts, path, "test-" + m.group(1), false);
      }
    }
  }

  private static Object valueAt(Object node, String path) {
    for (String key : path.split("\\.", -1)) {
      node = node instanceof Map ? ((Map<?, ?>) node).get(key) : null;
    }
    return node;
  }

  // Where this SDK sets an option a case names.
  private static String pathOf(String name) {
    return RunnerSupport.pathOf(name);
  }

  // A value at a dotted path, merged with a map already there unless it replaces it.
  private static void place(Map<String, Object> node, String path, Object value, boolean replace) {
    String[] keys = path.split("\\.", -1);
    for (int i = 0; i < keys.length - 1; i++) {
      Object next = node.get(keys[i]);
      Map<String, Object> copy = next instanceof Map
          ? new LinkedHashMap<>((Map<String, Object>) next) : new LinkedHashMap<>();
      node.put(keys[i], copy);
      node = copy;
    }
    String last = keys[keys.length - 1];
    Object here = node.get(last);
    if (!replace && here instanceof Map && value instanceof Map) {
      Map<String, Object> merged = new LinkedHashMap<>((Map<String, Object>) here);
      merged.putAll((Map<String, Object>) value);
      node.put(last, merged);
    }
    else {
      node.put(last, value);
    }
  }

  // An `extend` entry a case names becomes a feature of that name whose stages
  // do nothing, as an instance a caller extends the client with.
  private static void extended(Map<String, Object> given) {
    String[] keys = pathOf("extend").split("\\.", -1);
    Map<String, Object> holder = given;
    for (int i = 0; i < keys.length - 1 && null != holder; i++) {
      holder = mapOrNull(holder.get(keys[i]));
    }
    String last = keys[keys.length - 1];
    if (null == holder || !(holder.get(last) instanceof List)) {
      return;
    }
    List<Object> out = new ArrayList<>();
    for (Object item : (List<Object>) holder.get(last)) {
      Object name = item instanceof Map ? ((Map<String, Object>) item).get("name") : null;
      out.add(name instanceof String ? new BaseFeature((String) name, "0.0.0", true) : item);
    }
    holder.put(last, out);
  }

  // A token endpoint scripted as the case's own `res` scripts the API. A
  // feature asks it through system.fetch, beneath the transport.
  private static java.util.function.BiFunction<String, Map<String, Object>, Object> exchangeFetch(
      Object res, List<String> sent, List<Map<String, Object>> got) {
    Object script = res instanceof List && !((List<Object>) res).isEmpty() ? res
        : List.of(Map.of("status", 200, "body", new LinkedHashMap<String, Object>()));
    Utility.FetcherFn answer = scriptedFetcher(script, sent, new ArrayList<>(), got);
    return (url, fetchdef) -> answer.fetch(null, url, fetchdef);
  }

  // A case's features, and off where the case does not name it: the mock
  // transport, so test mode answers from the case's script, and each feature the
  // project starts for every client.
  private static void scripted(Map<String, Object> opts, Object feature) {
    boolean mapped = feature instanceof Map;
    List<Object> list = feature instanceof List ? new ArrayList<>((List<Object>) feature) : new ArrayList<>();
    Map<String, Object> byName = mapped ? new LinkedHashMap<>((Map<String, Object>) feature) : new LinkedHashMap<>();
    List<Object> named = new ArrayList<>(byName.keySet());
    for (Object item : list) {
      named.add(item instanceof Map ? ((Map<String, Object>) item).get("name") : null);
    }
    Map<String, Object> off = new LinkedHashMap<>();
    Object carried = Config.sharedConfig().get("feature");
    for (String name : (carried instanceof Map
        ? (Map<String, Object>) carried : new LinkedHashMap<String, Object>()).keySet()) {
      boolean on = "test".equals(name) ? !mapped : RunnerSupport.turnedOn(new LinkedHashMap<>(), name);
      if (!on || named.contains(name)) {
        continue;
      }
      String path = pathOf("feature." + name + ".active");
      String own = pathOf("feature") + "." + name + ".";
      if (path.startsWith(own)) {
        place(off, name + "." + path.substring(own.length()), false, false);
      } else {
        place(opts, path, false, false);
      }
    }
    for (Map.Entry<String, Object> own : off.entrySet()) {
      byName.put(own.getKey(), own.getValue());
      Map<String, Object> entry = new LinkedHashMap<>((Map<String, Object>) own.getValue());
      entry.put("name", own.getKey());
      list.add(entry);
    }
    Object out = mapped ? byName : list.isEmpty() ? feature : list;
    if (null != out) {
      place(opts, pathOf("feature"), out, true);
    }
  }

  // A case names an option by its id, or a path it was set at, and may give it
  // in a former form: each is placed where this SDK sets it, before tokens are
  // read, so a token stays as the case wrote it.
  private static Map<String, Object> translated(Map<String, Object> kase) {
    Map<String, Object> given = new LinkedHashMap<>();
    if (kase.get("options") instanceof Map) {
      given.putAll((Map<String, Object>) kase.get("options"));
    }
    if (kase.containsKey("feature")) {
      given.put("feature", kase.get("feature"));
    }
    Map<String, Object> options = RunnerSupport.translated(given);
    String[] keys = pathOf("feature").split("\\.", -1);
    Map<String, Object> holder = options;
    for (int i = 0; i < keys.length - 1 && null != holder; i++) {
      holder = mapOrNull(holder.get(keys[i]));
    }
    Map<String, Object> out = new LinkedHashMap<>(kase);
    out.remove("feature");
    String last = keys[keys.length - 1];
    if (null != holder && holder.containsKey(last)) {
      out.put("feature", holder.remove(last));
    }
    out.put("options", options);
    return out;
  }

  /**
   * Every operation this SDK declares, in a stable order, reads first.
   *
   * <p>The corpus cannot name an entity - it is shared by SDKs with none in
   * common - so the runner finds them here. An entity accessor is a client
   * method taking one Map and returning something that answers getName().
   */
  private static List<Op> candidates(ProjectNameSDK client) {
    Map<String, Object[]> found = new TreeMap<>();

    for (Method m : client.getClass().getMethods()) {
      if (1 != m.getParameterCount() || !Map.class.isAssignableFrom(m.getParameterTypes()[0])) {
        continue;
      }
      if (!Entity.class.isAssignableFrom(m.getReturnType())) {
        continue;
      }
      Object ent;
      String entname;
      try {
        ent = m.invoke(client, new Object[] {null});
        entname = ((Entity) ent).getName();
      }
      catch (Exception e) {
        continue;
      }
      if (null == entname || entname.isEmpty()) {
        continue;
      }
      found.put(entname, new Object[] {m, ent});
    }

    List<Op> out = new ArrayList<>();
    for (Map.Entry<String, Object[]> e : found.entrySet()) {
      Method accessor = (Method) e.getValue()[0];
      Object ent = e.getValue()[1];
      for (String opname : FEATURE_CORPUS_OPS) {
        Method call;
        try {
          call = ent.getClass().getMethod(opname, Map.class, Map.class);
        }
        catch (NoSuchMethodException ex) {
          continue;
        }
        out.add(new Op(e.getKey() + "." + opname, accessor, call));
      }
    }

    java.util.Map<String, Integer> safe = java.util.Map.of("list", 0, "load", 1);
    out.sort(java.util.Comparator
        .<Op>comparingInt(o -> safe.getOrDefault(o.key.substring(o.key.indexOf('.') + 1), 2))
        .thenComparing(o -> o.key));
    return out;
  }

  private static Object invoke(ProjectNameSDK client, Op op, Map<String, Object> ctrl)
      throws Exception {
    return invoke(client, op, ctrl, new LinkedHashMap<String, Object>());
  }

  private static Object invoke(ProjectNameSDK client, Op op, Map<String, Object> ctrl,
      Map<String, Object> args) throws Exception {
    Object ent = op.accessor.invoke(client, new Object[] {null});
    try {
      return op.call.invoke(ent, new LinkedHashMap<String, Object>(args), ctrl);
    }
    catch (java.lang.reflect.InvocationTargetException ite) {
      // Unwrap: a reflective call reports the SDK's error as its cause, and a
      // case asserting an error code needs the error itself.
      Throwable cause = ite.getCause();
      if (cause instanceof Exception) {
        throw (Exception) cause;
      }
      throw ite;
    }
  }

  private record Sent(Object method, String path) {}

  /**
   * The method and the path of the request an operation sends against a plain
   * 200 with no feature active; null where the call does not complete.
   */
  private static Sent requestSent(Op cand, Map<String, Object> args) {
    List<String> urls = new ArrayList<>();
    List<Map<String, Object>> got = new ArrayList<>();
    try {
      invoke(buildClient(Map.of(), urls, new ArrayList<>(), got), cand, new LinkedHashMap<>(), args);
    }
    catch (Exception e) {
      return null;
    }
    return got.isEmpty() ? null : new Sent(got.get(0).get("method"),
        urls.get(0).split("[?#]", 2)[0].replaceAll("/+$", ""));
  }

  /**
   * Pick operations by DRIVING them. Declared operations are not all callable
   * with no arguments (a required path parameter, a body), and a case failing
   * for that reason would read as a feature defect. So would one driving an op
   * that a feature of the case does not act on.
   */
  private static List<Op> usableOps(int want, Acts acts, BiPredicate<Op, String> fits) {
    List<Op> picked = new ArrayList<>();
    ProjectNameSDK probe = buildClient(Map.of());
    for (Op cand : candidates(probe)) {
      String opname = cand.key.substring(cand.key.indexOf('.') + 1);
      if (!acts.ops().stream().allMatch((ops) -> ops.contains(opname))) {
        continue;
      }
      if (acts.numbered() && !pagesByNumber(probe, cand)) {
        continue;
      }
      if (acts.whole() && !answersWhole(probe, cand)) {
        continue;
      }
      Sent req = requestSent(cand, Map.of());
      if (null == req || !fits.test(cand, req.path())
          || !acts.methods().stream().allMatch((methods) -> methods.contains(req.method()))) {
        continue;
      }
      picked.add(cand);
      if (picked.size() >= want) {
        break;
      }
    }
    return picked;
  }

  /**
   * What some features act on: a list for each `ops` option, which names
   * operations, and for each `methods` option, which names request methods.
   * The cases of `paging` script a list that is asked for by page number, and
   * those of `streaming` an answer that is the list alone.
   */
  private record Acts(
      List<List<Object>> ops, List<List<Object>> methods, boolean numbered, boolean whole) {}

  private static Acts actsOn(List<String> features) {
    List<List<List<Object>>> acts = new ArrayList<>();
    for (String key : List.of("ops", "methods")) {
      List<List<Object>> named = new ArrayList<>();
      for (String feature : features) {
        Object list = nodeAt(Config.sharedConfig(), "feature", feature, "options", key);
        if (list instanceof List) {
          named.add((List<Object>) list);
        }
      }
      acts.add(named);
    }
    java.util.function.Predicate<String> has = (feature) -> features.contains(feature)
        && null != nodeAt(Config.sharedConfig(), "feature", feature);
    return new Acts(acts.get(0), acts.get(1), has.test("paging"), has.test("streaming"));
  }

  private static Object nodeAt(Object node, String... path) {
    for (String key : path) {
      node = node instanceof Map ? ((Map<String, Object>) node).get(key) : null;
    }
    return node;
  }

  /**
   * Whether every endpoint of an operation answers with its records alone, and
   * not under a field of the body, as many APIs and all of GraphQL do.
   */
  private static boolean answersWhole(ProjectNameSDK client, Op op) {
    for (Object point : pointsOf(client, op)) {
      Object res = nodeAt(point, "transform", "res");
      if (null != res && !"".equals(res) && !"`body`".equals(res)) {
        return false;
      }
    }
    return true;
  }

  /**
   * Whether every endpoint of an operation is asked for by page number and
   * keeps the parts of a page where the cases of `paging` script them.
   */
  private static boolean pagesByNumber(ProjectNameSDK client, Op op) {
    for (Object point : pointsOf(client, op)) {
      Object form = nodeAt(point, "transform", "page");
      java.util.function.Function<String, String> at = (part) ->
          nodeAt(form, part) instanceof String ? ((String) nodeAt(form, part)).replace("`", "") : "";
      List<Object> query = new ArrayList<>();
      if (nodeAt(point, "args", "query") instanceof List) {
        for (Object arg : (List<Object>) nodeAt(point, "args", "query")) {
          query.add(nodeAt(arg, "name"));
          query.add(nodeAt(arg, "orig"));
        }
      }
      Object fields = nodeAt(point, "fields");
      List<Object> body = fields instanceof List ? (List<Object>) fields : List.of();
      if ("graphql".equals(nodeAt(point, "kind")) || !at.apply("cursor").isEmpty()
          || !List.of("", "body.next").contains(at.apply("next"))
          || !List.of("", "body.has_more").contains(at.apply("more"))
          || body.contains("page") || body.contains("cursor")
          || (query.contains("cursor") && !query.contains("page"))) {
        return false;
      }
    }
    return true;
  }

  private static final Map<Acts, List<Op>> ACTING = new LinkedHashMap<>();

  /** What a case may drive as `#OP1` and `#OP2`: each of its features acts on them. */
  private static List<Op> actingOps(List<String> features) {
    return ACTING.computeIfAbsent(actsOn(features), (acts) -> usableOps(2, acts, (cand, path) -> true));
  }

  private static final List<String> READ_OPS = List.of("list", "load");
  private static final List<String> WRITE_OPS = List.of("create", "update", "patch", "remove");

  /**
   * Whether a write to one path drops what a cache holds of another: the same
   * path, one below it, or its parent.
   */
  private static boolean drops(String write, String path) {
    return path.equals(write) || path.startsWith(write + "/")
        || path.equals(write.substring(0, Math.max(0, write.lastIndexOf('/'))));
  }

  private record Driven(Op op, String path) {}

  /**
   * A read and a write of one entity (#READ, #WRITE), a read being sent as a
   * GET and a write as anything else; item is a write of the same entity driven
   * with ITEM_ARGS (#ITEM). In a case with a cache, each write drops the read.
   */
  private record Pair(Driven read, Driven write, Op item) {}

  private static Pair usablePair(boolean cached) {
    List<Driven> reads = new ArrayList<>();
    for (Op cand : candidates(buildClient(Map.of()))) {
      String opname = cand.key.substring(cand.key.indexOf('.') + 1);
      boolean reading = READ_OPS.contains(opname);
      List<Driven> own = reads.stream()
          .filter((read) -> entityOf(read.op()).equals(entityOf(cand))).toList();
      if (!reading && (own.isEmpty() || !WRITE_OPS.contains(opname))) {
        continue;
      }
      Sent req = requestSent(cand, Map.of());
      if (null == req || reading != "GET".equals(req.method())) {
        continue;
      }
      Driven op = new Driven(cand, req.path());
      if (reading) {
        reads.add(op);
        continue;
      }
      for (Driven read : own) {
        if (!cached || drops(op.path(), read.path())) {
          return new Pair(read, op, usableItem(read, cached));
        }
      }
    }
    return null;
  }

  private static final Map<String, Object> ITEM_ARGS = Map.of("id", "corpus-item");

  private static String entityOf(Op op) {
    return op.key.substring(0, op.key.indexOf('.'));
  }

  private static Op usableItem(Driven read, boolean cached) {
    for (Op cand : candidates(buildClient(Map.of()))) {
      String opname = cand.key.substring(cand.key.indexOf('.') + 1);
      if (!entityOf(read.op()).equals(entityOf(cand))
          || !List.of("update", "patch", "remove").contains(opname)) {
        continue;
      }
      Sent req = requestSent(cand, ITEM_ARGS);
      if (null != req && !"GET".equals(req.method()) && (!cached || drops(req.path(), read.path()))) {
        return cand;
      }
    }
    return null;
  }

  /**
   * #OTHER: an operation of another entity, one that every feature of the case
   * acts on. In a case with a cache, the write of the pair drops nothing of it.
   */
  private static Op usableOther(Pair pair, Acts acts, boolean cached) {
    List<Op> found = usableOps(1, acts, (cand, path) ->
        !entityOf(cand).equals(entityOf(pair.read().op()))
            && !(cached && drops(pair.write().path(), path)));
    return found.isEmpty() ? null : found.get(0);
  }

  /** An operation's endpoints, read from the client's config. */
  private static List<Object> pointsOf(ProjectNameSDK client, Op op) {
    int dot = op.key.indexOf('.');
    Object points = nodeAt(client.getRootCtx().config, "entity", op.key.substring(0, dot), "op",
        op.key.substring(dot + 1), "points");
    return points instanceof List ? (List<Object>) points : List.of();
  }

  private static Object[] actionOf(Object point) {
    Object select = point instanceof Map ? ((Map<String, Object>) point).get("select") : null;
    Map<String, Object> sel = select instanceof Map ? (Map<String, Object>) select : Map.of();
    Object exist = sel.get("exist");
    return new Object[] {sel.get("$action"), exist instanceof List ? exist : List.of()};
  }

  /**
   * #ACTION and #ACTNAME: an operation with an action every endpoint carrying it
   * needs a field for. An operation's only endpoint is taken without that check.
   */
  private static Object[] usableAction() {
    ProjectNameSDK probe = buildClient(Map.of());
    for (Op cand : candidates(probe)) {
      List<Object> points = pointsOf(probe, cand);
      if (points.size() < 2) {
        continue;
      }
      for (Object point : points) {
        Object name = actionOf(point)[0];
        if (!(name instanceof String) || ((String) name).isEmpty()) {
          continue;
        }
        boolean every = true;
        for (Object other : points) {
          Object[] act = actionOf(other);
          if (name.equals(act[0]) && ((List<Object>) act[1]).isEmpty()) {
            every = false;
          }
        }
        if (every) {
          return new Object[] {cand, name};
        }
      }
    }
    return null;
  }

  /**
   * #ALT and #ACCEPT: an operation whose one endpoint declares a response type
   * beside its first, driven as usableOps drives an op.
   */
  private static Object[] usableAlt() {
    ProjectNameSDK probe = buildClient(Map.of());
    for (Op cand : candidates(probe)) {
      List<Object> points = pointsOf(probe, cand);
      Object res = 1 == points.size() && points.get(0) instanceof Map
          ? ((Map<String, Object>) points.get(0)).get("response") : null;
      Object alts = res instanceof Map ? ((Map<String, Object>) res).get("alternatives") : null;
      Object first = alts instanceof List && !((List<Object>) alts).isEmpty()
          ? ((List<Object>) alts).get(0) : null;
      Object accept = first instanceof Map ? ((Map<String, Object>) first).get("media") : null;
      if (!(accept instanceof String) || ((String) accept).isEmpty()) {
        continue;
      }
      try {
        invoke(buildClient(Map.of()), cand, new LinkedHashMap<>());
      }
      catch (Exception e) {
        continue;
      }
      return new Object[] {cand, accept};
    }
    return null;
  }

  /**
   * Each option written #SINK or #FAILSINK becomes a Consumer keeping what it
   * is called with in `sunk`; #FAILSINK then throws.
   */
  private static Object sinks(Object node, List<Object> sunk) {
    if ("#SINK".equals(node) || "#FAILSINK".equals(node)) {
      boolean failing = "#FAILSINK".equals(node);
      return (Consumer<Map<String, Object>>) (value) -> {
        sunk.add(value);
        if (failing) {
          throw new RuntimeException("corpus sink failure");
        }
      };
    }
    if (node instanceof List) {
      List<Object> out = new ArrayList<>();
      for (Object n : (List<Object>) node) {
        out.add(sinks(n, sunk));
      }
      return out;
    }
    if (node instanceof Map) {
      Map<String, Object> out = new LinkedHashMap<>();
      for (Map.Entry<String, Object> e : ((Map<String, Object>) node).entrySet()) {
        out.put(e.getKey(), sinks(e.getValue(), sunk));
      }
      return out;
    }
    return node;
  }

  /**
   * The cases of `paging` name the page and the cursor in their usual way and
   * start at page 1. A model or a project can name them otherwise.
   */
  private static Object fromPageOne(Object features) {
    if (features instanceof List) {
      for (Object item : (List<Object>) features) {
        Map<String, Object> entry = mapOrNull(item);
        if (null != entry && "paging".equals(entry.get("name"))) {
          entry.putIfAbsent("start", 1);
          entry.putIfAbsent("param", new LinkedHashMap<>(Map.of("page", "page", "cursor", "cursor")));
        }
      }
    }
    return features;
  }

  /** A `refused` case builds no client: construction fails, naming the text. */
  private static void refusal(Map<String, Object> kase, String label) {
    String want = String.valueOf(kase.get("refused"));
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("feature", sinks(kase.get("feature"), new ArrayList<>()));
    opts.put("options", kase.get("options"));
    opts.put("refused", want);
    try {
      buildClient(opts);
    }
    catch (RuntimeException e) {
      assertTrue(String.valueOf(e.getMessage()).contains(want),
          label + ": refused with \"" + e.getMessage() + "\", which does not name " + want);
      return;
    }
    fail(label + ": the client was built, want it refused naming " + want);
  }

  /** Read one operation through the entity's stream(); how many it yields. */
  private static long streamItems(ProjectNameSDK client, Op op, Map<String, Object> ctrl,
      Map<String, Object> args) throws Exception {
    Object ent = op.accessor.invoke(client, new Object[] {null});
    Method stream = ent.getClass().getMethod("stream", String.class, Map.class, Map.class);
    Map<String, Object> callopts = new LinkedHashMap<>();
    callopts.put("ctrl", ctrl);
    try {
      return ((java.util.stream.Stream<Object>) stream.invoke(ent,
          op.key.substring(op.key.indexOf('.') + 1), new LinkedHashMap<>(args), callopts)).count();
    }
    catch (java.lang.reflect.InvocationTargetException ite) {
      if (ite.getCause() instanceof Exception) {
        throw (Exception) ite.getCause();
      }
      throw ite;
    }
  }

  /**
   * #HMAC: a declared scheme that signs, and that a set sends alone; where the
   * case carries `format`, one that signs with exactly that compiled format.
   */
  private static Map<String, Object> signingScheme(ProjectNameSDK client, Object format) {
    Object schemes = client.getRootCtx().config.get("schemes");
    Object sets = client.getRootCtx().config.get("sets");
    List<Object> alone = new ArrayList<>();
    for (Map<String, Object> each : configMaps(sets)) {
      List<Map<String, Object>> inset = Option.setSchemes(each);
      if (1 == inset.size()) {
        alone.add(inset.get(0).get("name"));
      }
    }
    for (Object s : schemes instanceof List ? (List<Object>) schemes : List.of()) {
      Map<String, Object> scheme = (Map<String, Object>) s;
      if ("hmac".equals(scheme.get("kind")) && (!(sets instanceof List) || alone.contains(scheme.get("name")))
          && (null == format || java.util.Objects.equals(format, scheme.get("hmac")))) {
        return scheme;
      }
    }
    return null;
  }

  private static List<Map<String, Object>> configMaps(Object list) {
    List<Map<String, Object>> out = new ArrayList<>();
    for (Object item : list instanceof List ? (List<Object>) list : List.of()) {
      if (item instanceof Map) {
        out.add((Map<String, Object>) item);
      }
    }
    return out;
  }

  // The other scheme tokens: the first declared scheme of the kind that a set
  // sends alone, read from the sets, where a scheme that refreshes its token has its
  // own kind.
  private static final Map<String, String> KIND_TOKENS = kindTokens();

  private static Map<String, String> kindTokens() {
    Map<String, String> out = new LinkedHashMap<>();
    out.put("#APIKEY", "apikey");
    out.put("#BEARER", "bearer");
    out.put("#BASIC", "basic");
    out.put("#CLIENT", "client");
    out.put("#REFRESH", "refresh");
    return out;
  }

  private static final List<String> SCHEME_TOKENS =
      List.of("#APIKEY", "#BEARER", "#BASIC", "#CLIENT", "#REFRESH", "#HMAC");

  private static Map<String, String> schemeTokens(ProjectNameSDK client, Object format) {
    List<Map<String, Object>> alone = new ArrayList<>();
    for (Map<String, Object> each : configMaps(client.getRootCtx().config.get("sets"))) {
      List<Map<String, Object>> inset = Option.setSchemes(each);
      if (1 == inset.size()) {
        alone.add(inset.get(0));
      }
    }
    Map<String, String> tokens = new LinkedHashMap<>();
    for (Map.Entry<String, String> tok : KIND_TOKENS.entrySet()) {
      for (Map<String, Object> scheme : alone) {
        if (tok.getValue().equals(scheme.get("kind"))) {
          tokens.put(tok.getKey(), String.valueOf(scheme.get("name")));
          break;
        }
      }
    }
    Map<String, Object> signing = signingScheme(client, format);
    if (null != signing) {
      tokens.put("#HMAC", String.valueOf(signing.get("name")));
    }
    return tokens;
  }

  // Every scheme a set sends, once.
  private static List<Map<String, Object>> declaredSchemes(ProjectNameSDK client) {
    List<Map<String, Object>> out = new ArrayList<>();
    List<Object> names = new ArrayList<>();
    for (Map<String, Object> each : configMaps(client.getRootCtx().config.get("sets"))) {
      for (Map<String, Object> scheme : Option.setSchemes(each)) {
        if (!names.contains(scheme.get("name"))) {
          names.add(scheme.get("name"));
          out.add(scheme);
        }
      }
    }
    return out;
  }

  /**
   * A case's `credential` gives values by scheme token and slot, each set by the
   * id of the option the slot binds: the options, then the first token whose
   * scheme binds no option for a slot the case gives, else null.
   */
  private static Object[] credentialOptions(ProjectNameSDK client, Object credential,
      Map<String, String> tokens) {
    Map<String, Object> options = new LinkedHashMap<>();
    Map<String, Object> given = mapOrNull(credential);
    for (String tok : null == given ? List.<String>of() : new TreeMap<>(given).keySet()) {
      Map<String, Object> scheme = null;
      for (Map<String, Object> s : declaredSchemes(client)) {
        if (tokens.containsKey(tok) && tokens.get(tok).equals(s.get("name"))) {
          scheme = s;
        }
      }
      Map<String, Object> slots = mapOrNull(given.get(tok));
      for (String slot : null == slots ? List.<String>of() : new TreeMap<>(slots).keySet()) {
        Map<String, Object> bound = null == scheme ? null : mapOrNull(scheme.get("slot"));
        Object id = null == bound ? null : bound.get(slot);
        if (!(id instanceof String)) {
          return new Object[] {options, tok};
        }
        options.put((String) id, slots.get(slot));
      }
    }
    return new Object[] {options, null};
  }

  // The case with its credential among its options.
  private static Map<String, Object> credentialed(Map<String, Object> kase, Map<String, Object> credential) {
    Map<String, Object> out = new LinkedHashMap<>(kase);
    Map<String, Object> options = new LinkedHashMap<>();
    Map<String, Object> given = mapOrNull(kase.get("options"));
    if (null != given) {
      options.putAll(given);
    }
    options.putAll(credential);
    out.put("options", options);
    return out;
  }

  /**
   * A case with `required: true` runs only where a client made without its
   * credential is refused: a set lists one, and no feature the model switches
   * on supplies it later. With `required: false`, only where the sets list none.
   */
  private static String requiredLacking(ProjectNameSDK client, Object kaseRaw) {
    Object required = kaseRaw instanceof Map ? ((Map<String, Object>) kaseRaw).get("required") : null;
    if (!(required instanceof Boolean)) {
      return null;
    }
    Map<String, Object> config = client.getRootCtx().config;
    List<Map<String, Object>> sets = configMaps(config.get("sets"));
    boolean listed = false;
    for (Map<String, Object> each : sets) {
      listed = listed || (each.get("credential") instanceof List && !((List<Object>) each.get("credential")).isEmpty());
    }
    boolean supplied = false;
    for (String name : List.of("secrets", "station")) {
      supplied = supplied || RunnerSupport.turnedOn(new LinkedHashMap<>(), name);
    }
    if ((Boolean) required) {
      return listed && !supplied ? null : "a credential the project requires";
    }
    return !sets.isEmpty() && !listed ? null : "a credential the project does not require";
  }

  /**
   * Each request a case expects, in order: its path, its whole query, the
   * headers it names, matched in any case and null where one must be
   * absent, its body, and the credential each scheme it names places. A path
   * is compared without its leading slash, which an SDK with no base omits.
   */
  private static void checkSent(List<String> sent, List<Map<String, Object>> got,
      Object expectRaw, String label, List<Map<String, Object>> schemes) {
    List<Object> expect = (List<Object>) expectRaw;
    assertEquals(expect.size(), sent.size(), label + ": requests sent: " + String.join(" | ", sent));
    for (int i = 0; i < expect.size(); i++) {
      Map<String, Object> want = (Map<String, Object>) expect.get(i);
      String rest = sent.get(i).replaceFirst("(?i)^(?:[a-z][a-z0-9+.-]*:)?//[^/?#]*", "");
      int mark = rest.indexOf('?');
      String path = mark < 0 ? rest : rest.substring(0, mark);
      String rawquery = mark < 0 ? "" : rest.substring(mark + 1);
      if (want.get("path") != null) {
        assertEquals(String.valueOf(want.get("path")).replaceFirst("^/+", ""),
            path.replaceFirst("^/+", ""), label + ": request " + i + " path");
      }
      if (want.get("query") instanceof Map) {
        Map<String, Object> query = new TreeMap<>();
        for (String pair : rawquery.split("&")) {
          if (pair.isEmpty()) {
            continue;
          }
          int eq = pair.indexOf('=');
          query.put(
              java.net.URLDecoder.decode(eq < 0 ? pair : pair.substring(0, eq),
                  java.nio.charset.StandardCharsets.UTF_8),
              java.net.URLDecoder.decode(eq < 0 ? "" : pair.substring(eq + 1),
                  java.nio.charset.StandardCharsets.UTF_8));
        }
        assertEquals(new TreeMap<>((Map<String, Object>) want.get("query")), query,
            label + ": request " + i + " query");
      }
      Object wantHeaders = want.get("headers");
      for (Map.Entry<String, Object> h : wantHeaders instanceof Map
          ? ((Map<String, Object>) wantHeaders).entrySet() : Map.<String, Object>of().entrySet()) {
        Object have = null;
        for (Map.Entry<String, Object> g
            : ((Map<String, Object>) got.get(i).get("headers")).entrySet()) {
          if (g.getKey().equalsIgnoreCase(h.getKey())) {
            have = g.getValue();
          }
        }
        assertEquals(h.getValue(), have, label + ": request " + i + " header " + h.getKey());
      }
      if (want.get("body") != null) {
        Object body = want.get("body") instanceof String ? got.get(i).get("body")
            : decoded((Map<String, Object>) got.get(i).get("headers"), got.get(i).get("body"));
        assertEquals(want.get("body"), body, label + ": request " + i + " body");
      }
      if (want.containsKey("credential")) {
        // null: no declared scheme's place carries anything.
        Map<String, Object> each = new TreeMap<>();
        if (null == want.get("credential")) {
          for (Map<String, Object> scheme : schemes) {
            each.put(String.valueOf(scheme.get("name")), null);
          }
        }
        else {
          each.putAll((Map<String, Object>) want.get("credential"));
        }
        for (Map.Entry<String, Object> entry : each.entrySet()) {
          Map<String, Object> scheme = null;
          for (Map<String, Object> s : schemes) {
            if (entry.getKey().equals(s.get("name"))) {
              scheme = s;
            }
          }
          assertNotNull(scheme, label + ": request " + i + ": no declared scheme " + entry.getKey());
          String has = carried(rest, (Map<String, Object>) got.get(i).get("headers"), scheme);
          if (Boolean.TRUE.equals(entry.getValue())) {
            assertNotNull(has, label + ": request " + i + " carries no credential for " + entry.getKey());
          }
          else {
            assertEquals(null == entry.getValue() ? null : formed(scheme, String.valueOf(entry.getValue())),
                has, label + ": request " + i + " credential for " + entry.getKey());
          }
        }
      }
    }
  }

  private static Object headerOf(Map<String, Object> headers, String name) {
    for (Map.Entry<String, Object> h : null == headers ? Map.<String, Object>of().entrySet() : headers.entrySet()) {
      if (h.getKey().equalsIgnoreCase(name)) {
        return h.getValue();
      }
    }
    return null;
  }

  // What a request carries where a scheme places its credential: a header,
  // query parameter or cookie by name, or the header a signature goes in.
  private static String carried(String url, Map<String, Object> headers, Map<String, Object> scheme) {
    boolean signs = "hmac".equals(scheme.get("kind"));
    Map<String, Object> auth = mapOrNull(scheme.get("auth"));
    Object in = null == auth ? null : auth.get("in");
    String where = signs || !(in instanceof String) || "".equals(in) ? "header" : (String) in;
    Map<String, Object> format = mapOrNull(scheme.get("hmac"));
    Object named = signs ? (null == format ? null : format.get("header")) : null == auth ? null : auth.get("name");
    String name = named instanceof String && !"".equals(named) ? (String) named : signs ? "" : "Authorization";
    List<String> found = new ArrayList<>();
    if ("query".equals(where)) {
      int mark = url.indexOf('?');
      for (String pair : mark < 0 ? new String[0] : url.substring(mark + 1).split("&", -1)) {
        String[] kv = pair.split("=", 2);
        if (name.equals(java.net.URLDecoder.decode(kv[0], java.nio.charset.StandardCharsets.UTF_8))) {
          found.add(java.net.URLDecoder.decode(1 < kv.length ? kv[1] : "", java.nio.charset.StandardCharsets.UTF_8));
        }
      }
    }
    else if ("cookie".equals(where)) {
      Object cookie = headerOf(headers, "cookie");
      for (String piece : String.valueOf(null == cookie ? "" : cookie).split(";")) {
        String trimmed = piece.trim();
        if (trimmed.startsWith(name + "=")) {
          found.add(trimmed.substring(name.length() + 1));
        }
      }
    }
    else if (null != headerOf(headers, name)) {
      found.add(String.valueOf(headerOf(headers, name)));
    }
    found.removeIf(String::isEmpty);
    return found.isEmpty() ? null : String.join(", ", found);
  }

  private static String formed(Map<String, Object> scheme, String value) {
    Map<String, Object> auth = mapOrNull(scheme.get("auth"));
    Object in = null == auth ? null : auth.get("in");
    Object prefix = null == auth ? null : auth.get("prefix");
    boolean header = !(in instanceof String) || "".equals(in) || "header".equals(in);
    return !header || !(prefix instanceof String) || "".equals(prefix) ? value : prefix + " " + value;
  }

  // A body stated as a map is compared as the map the request's body encodes,
  // by the content type it names.
  private static Object decoded(Map<String, Object> headers, Object body) {
    String text = body instanceof String ? (String) body : "";
    Object ctype = headerOf(headers, "content-type");
    if (String.valueOf(null == ctype ? "" : ctype).toLowerCase(java.util.Locale.ROOT)
        .startsWith("application/x-www-form-urlencoded")) {
      Map<String, Object> out = new LinkedHashMap<>();
      for (String pair : text.split("&")) {
        if (pair.isEmpty()) {
          continue;
        }
        String[] kv = pair.split("=", 2);
        out.put(java.net.URLDecoder.decode(kv[0], java.nio.charset.StandardCharsets.UTF_8),
            java.net.URLDecoder.decode(1 < kv.length ? kv[1] : "", java.nio.charset.StandardCharsets.UTF_8));
      }
      return out;
    }
    try {
      Object parsed = Json.parseOrNull(text);
      return null == parsed ? body : parsed;
    }
    catch (RuntimeException e) {
      return body;
    }
  }

  /**
   * One step: it may wait, may add request headers, may cancel its call
   * `cancel` ms after it starts, and may pass `args` as the first argument.
   * A `stream` step reads the operation through stream(), and `items` is
   * how many it yields. The call must settle `within` ms of its start.
   */
  private static Object step(ProjectNameSDK client, Op op, Map<String, Object> step,
      Map<String, Object> ctrl) throws Exception {
    if (step.get("wait") instanceof Number) {
      Thread.sleep(((Number) step.get("wait")).longValue());
    }
    long started = System.nanoTime();
    if (step.get("cancel") instanceof Number) {
      java.util.concurrent.CompletableFuture<Object> signal =
          new java.util.concurrent.CompletableFuture<>();
      java.util.concurrent.CompletableFuture.delayedExecutor(
          ((Number) step.get("cancel")).longValue(), java.util.concurrent.TimeUnit.MILLISECONDS)
          .execute(() -> signal.cancel(true));
      Map<String, Object> withsignal = new LinkedHashMap<>(ctrl);
      withsignal.put("signal", signal);
      ctrl = withsignal;
    }
    if (step.get("headers") instanceof Map) {
      Map<String, Object> headers = new LinkedHashMap<>();
      if (ctrl.get("headers") instanceof Map) {
        headers.putAll((Map<String, Object>) ctrl.get("headers"));
      }
      headers.putAll((Map<String, Object>) step.get("headers"));
      Map<String, Object> withheaders = new LinkedHashMap<>(ctrl);
      withheaders.put("headers", headers);
      ctrl = withheaders;
    }
    try {
      return stepCall(client, op, step, ctrl);
    }
    finally {
      long took = (System.nanoTime() - started) / 1_000_000L;
      if (step.get("within") instanceof Number && took > ((Number) step.get("within")).longValue()) {
        throw new IllegalStateException(op.key + ": settled after " + took + " ms, want within " +
            step.get("within") + " ms");
      }
    }
  }

  private static Object stepCall(ProjectNameSDK client, Op op, Map<String, Object> step,
      Map<String, Object> ctrl) throws Exception {
    // A `direct` step is a raw request, which fails unless it answers 2xx.
    if (step.get("direct") instanceof Map) {
      Map<String, Object> fetchargs = new LinkedHashMap<>((Map<String, Object>) step.get("direct"));
      fetchargs.put("ctrl", ctrl);
      Map<String, Object> res = client.direct(fetchargs);
      if (!Boolean.TRUE.equals(res.get("ok"))) {
        throw res.get("err") instanceof RuntimeException ? (RuntimeException) res.get("err")
            : new IllegalStateException("direct: " + res.get("status"));
      }
      return res;
    }
    Map<String, Object> args = step.get("args") instanceof Map
        ? (Map<String, Object>) step.get("args") : new LinkedHashMap<>();
    if (Boolean.TRUE.equals(step.get("stream"))) {
      long items = streamItems(client, op, ctrl, args);
      if (step.get("items") instanceof Number) {
        assertEquals(((Number) step.get("items")).longValue(), items, op.key + ": items streamed");
      }
      return items;
    }
    return invoke(client, op, ctrl, args);
  }

  /**
   * Runs a step once, or with `together: N` as N overlapping calls, and
   * returns each call's exception, or null.
   */
  private static List<Throwable> calls(ProjectNameSDK client, Op op, Map<String, Object> step,
      Map<String, Object> ctrl) throws InterruptedException {
    int n = step.get("together") instanceof Number ? ((Number) step.get("together")).intValue() : 1;
    Throwable[] errs = new Throwable[n];
    List<Thread> threads = new ArrayList<>();
    for (int i = 0; i < n; i++) {
      final int k = i;
      Thread t = new Thread(() -> {
        try {
          step(client, op, step, ctrl);
        }
        catch (Throwable e) {
          errs[k] = e;
        }
      });
      threads.add(t);
      t.start();
    }
    for (Thread t : threads) {
      t.join();
    }
    return java.util.Arrays.asList(errs);
  }

  /** The most requests seen in any window of `ms`. */
  private static int busiest(List<Long> sent, long ms) {
    int most = 0;
    for (long from : sent) {
      int count = 0;
      for (long t : sent) {
        if (from <= t && t < from + ms) {
          count++;
        }
      }
      most = Math.max(most, count);
    }
    return most;
  }

  /** Replace #OPn throughout a case, keys included. */
  private static Object resolve(Object node, Map<String, String> tokens) {
    if (node instanceof String) {
      String out = (String) node;
      for (Map.Entry<String, String> t : tokens.entrySet()) {
        out = out.replace(t.getKey(), t.getValue());
      }
      return out;
    }
    if (node instanceof List) {
      List<Object> out = new ArrayList<>();
      for (Object n : (List<Object>) node) {
        out.add(resolve(n, tokens));
      }
      return out;
    }
    if (node instanceof Map) {
      Map<String, Object> out = new LinkedHashMap<>();
      for (Map.Entry<String, Object> e : ((Map<String, Object>) node).entrySet()) {
        out.put((String) resolve(e.getKey(), tokens), resolve(e.getValue(), tokens));
      }
      return out;
    }
    return node;
  }

  /** The highest #OPn a case mentions. */
  private static int tokensUsed(Object kase) {
    Matcher m = Pattern.compile("#OP(\\d+)").matcher(RunnerSupport.jsonStr(kase));
    int max = 0;
    while (m.find()) {
      max = Math.max(max, Integer.parseInt(m.group(1)));
    }
    return max;
  }

  /**
   * One named member of the record, whether the record is a map or a POJO.
   *
   * <p>The aggregates are typed classes here and plain maps in the dynamic
   * donors, so the corpus - which knows only field names - reaches both
   * through a public field or a map key.
   */
  private static Object[] member(Object actual, String key) {
    if (null == actual) {
      return new Object[] {null, false};
    }
    if (actual instanceof Map) {
      Map<String, Object> m = (Map<String, Object>) actual;
      return m.containsKey(key)
          ? new Object[] {m.get(key), true}
          : new Object[] {null, false};
    }
    try {
      Field f = actual.getClass().getField(key);
      return new Object[] {f.get(actual), true};
    }
    catch (Exception e) {
      return new Object[] {null, false};
    }
  }

  /**
   * Assert that `actual` contains `expect`, recursively. Cases assert only the
   * fields they are about, so a full equality check would force every case to
   * restate the whole record.
   */
  private void subset(Object actual, Object expect, String path) {
    if (expect instanceof Map) {
      for (Map.Entry<String, Object> e : ((Map<String, Object>) expect).entrySet()) {
        Object[] got = member(actual, e.getKey());
        assertTrue((Boolean) got[1], path + "." + e.getKey() + ": no such member");
        subset(got[0], e.getValue(), path + "." + e.getKey());
      }
      return;
    }

    if (expect instanceof List) {
      List<Object> want = (List<Object>) expect;
      assertTrue(actual instanceof List && ((List<Object>) actual).size() == want.size(),
          path + ": want " + want.size() + " item(s), got " + actual);
      for (int i = 0; i < want.size(); i++) {
        subset(((List<Object>) actual).get(i), want.get(i), path + "[" + i + "]");
      }
      return;
    }

    if (expect instanceof Boolean) {
      assertEquals(expect, actual, path);
      return;
    }

    if (expect instanceof Number) {
      assertTrue(actual instanceof Number, path + ": expected a number, got " + actual);
      // Money is float arithmetic; compare with a tolerance far below any
      // amount a case states.
      assertEquals(((Number) expect).doubleValue(), ((Number) actual).doubleValue(), 1e-9, path);
      return;
    }

    assertEquals(expect, actual, path);
  }

  /**
   * The feature's own record, found by NAME.
   *
   * <p>Named, not typed: a project that trimmed the feature has no such class,
   * and a runner that referred to one would not compile there.
   */
  private static Object record(ProjectNameSDK client, String name) {
    for (Feature f : client.features) {
      if (name.equals(f.getName())) {
        return f;
      }
    }
    return null;
  }

  private static List<String> featuresOf(Object kaseRaw) {
    Object spec = kaseRaw instanceof Map ? ((Map<String, Object>) kaseRaw).get("feature") : null;
    List<String> names = new ArrayList<>();
    if (spec instanceof List) {
      for (Object f : (List<Object>) spec) {
        if (f instanceof Map && ((Map<String, Object>) f).get("name") instanceof String) {
          names.add((String) ((Map<String, Object>) f).get("name"));
        }
      }
    }
    else if (spec instanceof Map) {
      names.addAll(new TreeMap<>((Map<String, Object>) spec).keySet());
    }
    return names;
  }

  /**
   * The first feature a case composes that this SDK neither generates nor is
   * extended with by the case. Such a case is skipped rather than failed.
   */
  private static String missingFeature(Object kaseRaw, Map<String, Boolean> have) {
    Map<String, Object> options = kaseRaw instanceof Map
        ? mapOrNull(((Map<String, Object>) kaseRaw).get("options")) : null;
    List<Object> carried = new ArrayList<>();
    Object extend = null == options ? null : options.get("extend");
    for (Object item : extend instanceof List ? (List<Object>) extend : List.of()) {
      if (item instanceof Map) {
        carried.add(((Map<String, Object>) item).get("name"));
      }
    }
    for (String name : featuresOf(kaseRaw)) {
      Boolean known = have.get(name);
      if (null == known) {
        known = FeatureHarness.fhHasFeature(name);
        have.put(name, known);
      }
      if (!known && !carried.contains(name)) {
        return name;
      }
    }
    return null;
  }

  /**
   * The first option a case sets that the model switched off: one retired, or a
   * feature's own, which validation refuses. The case is skipped too. It may name
   * the option by the key the feature's source reads.
   */
  private static String missingOption(Object kaseRaw) {
    Map<String, Object> kase = kaseRaw instanceof Map ? (Map<String, Object>) kaseRaw : Map.of();
    Object feature = kase.get("feature");
    TreeSet<String> given = new TreeSet<>();
    givenOptions(kase.get("options"), "", given);
    givenOptions(feature, "feature.", given);
    for (Object item : feature instanceof List ? (List<Object>) feature : List.of()) {
      givenOptions(item, "feature." + ((Map<String, Object>) item).get("name") + ".", given);
    }
    for (Map.Entry<String, OptionEntry> e : new TreeMap<>(Option.OPTION).entrySet()) {
      OptionEntry entry = e.getValue();
      boolean off = null != entry.retired() || (null != entry.feature() && !entry.active());
      String key = "feature." + entry.feature() + "." + entry.key();
      if (off && (given.contains(e.getKey()) || given.contains(entry.path()) || given.contains(key))) {
        return e.getKey();
      }
    }
    return null;
  }

  private static void givenOptions(Object node, String prefix, TreeSet<String> given) {
    if (node instanceof Map) {
      for (Map.Entry<String, Object> e : ((Map<String, Object>) node).entrySet()) {
        given.add(prefix + e.getKey());
        givenOptions(e.getValue(), prefix + e.getKey() + ".", given);
      }
    }
  }

  // Every case of a section was skipped, each for the reason printed: this SDK
  // lacks what they need, which is no failure of it.
  private static void inert(String section) {
    System.err.println(section + ": inert (this SDK can drive none of its cases)");
  }

  private static boolean lacksOption(Object rawCase, String rawName) {
    String option = missingOption(rawCase);
    if (null != option) {
      System.err.println(String.format(
          "skip \"%s\": needs the %s option, which this SDK does not have", rawName, option));
    }
    return null != option;
  }

  /** A binary slot the corpus can drive, and the path parameters its endpoints need. */
  private static final class SlotRef {
    final Method accessor;
    final String slot;
    final String media;
    final Map<String, Object> params;

    SlotRef(Method accessor, String slot, String media, Map<String, Object> params) {
      this.accessor = accessor;
      this.slot = slot;
      this.media = media;
      this.params = params;
    }
  }

  private static String slotOf(Object point) {
    Object act = point instanceof Map && ((Map<String, Object>) point).get("select") instanceof Map
        ? ((Map<String, Object>) ((Map<String, Object>) point).get("select")).get("$action") : null;
    return null == act ? "" : String.valueOf(act);
  }

  private static boolean binaryPart(Object point, String part) {
    Object node = point instanceof Map ? ((Map<String, Object>) point).get(part) : null;
    return node instanceof Map && "raw".equals(((Map<String, Object>) node).get("kind"))
        && Boolean.TRUE.equals(((Map<String, Object>) node).get("binary"));
  }

  private static List<Object> pointsOf(Map<String, Object> ops, String name) {
    Object op = ops.get(name);
    Object points = op instanceof Map ? ((Map<String, Object>) op).get("points") : null;
    return points instanceof List ? (List<Object>) points : List.of();
  }

  /**
   * The first read slot, by entity then slot name, that its entity can also
   * write, neither way needing an argument outside its path. `#SLOT1` names
   * it, and `#MEDIA` is the media type its read declares.
   */
  private static SlotRef slotFor(ProjectNameSDK client) {
    Object entraw = Config.sharedConfig().get("entity");
    Map<String, Object> entities = entraw instanceof Map ? (Map<String, Object>) entraw : Map.of();
    Map<String, Method> accessor = new LinkedHashMap<>();
    for (Op op : candidates(client)) {
      accessor.put(op.key.substring(0, op.key.indexOf('.')), op.accessor);
    }
    for (String entity : new TreeMap<>(entities).keySet()) {
      if (null == accessor.get(entity)) {
        continue;
      }
      Object opsraw = ((Map<String, Object>) entities.get(entity)).get("op");
      Map<String, Object> ops = opsraw instanceof Map ? (Map<String, Object>) opsraw : Map.of();
      Map<String, List<Object>> reads = new TreeMap<>();
      for (Object pt : pointsOf(ops, "load")) {
        if (binaryPart(pt, "response")) {
          reads.computeIfAbsent(slotOf(pt), slot -> new ArrayList<>()).add(pt);
        }
      }
      Map<String, List<Object>> writes = new TreeMap<>();
      for (String name : List.of("update", "patch", "create")) {
        for (Object pt : pointsOf(ops, name)) {
          if (binaryPart(pt, "body")) {
            writes.computeIfAbsent(slotOf(pt), slot -> new ArrayList<>()).add(pt);
          }
        }
      }
      for (Map.Entry<String, List<Object>> slot : reads.entrySet()) {
        List<Object> write = writes.getOrDefault(slot.getKey(), List.of());
        List<Object> ends = new ArrayList<>(slot.getValue());
        ends.addAll(write);
        Map<String, Object> params = pathParams(ends);
        if (write.isEmpty() || null == params) {
          continue;
        }
        Object media = ((Map<String, Object>)
            ((Map<String, Object>) slot.getValue().get(0)).get("response")).get("media");
        return new SlotRef(accessor.get(entity), slot.getKey(),
            null == media ? "" : String.valueOf(media), params);
      }
    }
    return null;
  }

  /**
   * A value for each parameter in the paths of some endpoints; null where one
   * of them needs an argument besides, which no case gives.
   */
  private static Map<String, Object> pathParams(List<Object> points) {
    Map<String, Object> params = new LinkedHashMap<>();
    for (Object pt : points) {
      Map<String, Object> point = (Map<String, Object>) pt;
      Map<String, Object> names = new LinkedHashMap<>();
      Object parts = point.get("parts");
      for (Object part : parts instanceof List ? (List<Object>) parts : List.of()) {
        Matcher m = Pattern.compile("\\{([^{}/]+)\\}").matcher(String.valueOf(part));
        while (m.find()) {
          names.put(m.group(1), "p1");
        }
      }
      Object select = point.get("select");
      Object exist = select instanceof Map ? ((Map<String, Object>) select).get("exist") : null;
      if (exist instanceof List && !names.keySet().containsAll((List<Object>) exist)) {
        return null;
      }
      params.putAll(names);
    }
    return params;
  }

  /** The text a case states as a string or as a repeat rule. */
  private static String caseText(Object body) {
    if (body instanceof String) {
      return (String) body;
    }
    if (body instanceof Map && null != ((Map<String, Object>) body).get("repeat")) {
      Object times = ((Map<String, Object>) body).get("times");
      int n = times instanceof Number ? Math.max(0, ((Number) times).intValue()) : 0;
      return String.valueOf(((Map<String, Object>) body).get("repeat")).repeat(n);
    }
    return "";
  }

  private static String sentText(Object body) {
    try {
      if (null == body) {
        return "";
      }
      if (body instanceof byte[]) {
        return new String((byte[]) body, java.nio.charset.StandardCharsets.UTF_8);
      }
      if (body instanceof java.io.InputStream) {
        try (java.io.InputStream in = (java.io.InputStream) body) {
          return new String(in.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8);
        }
      }
      return String.valueOf(body);
    }
    catch (java.io.IOException e) {
      throw new java.io.UncheckedIOException(e);
    }
  }

  /**
   * A scripted transport for byte bodies: each answer's body is the case's
   * text as bytes, a raw read's as the stream the transport answers it with,
   * and every request is kept as it was sent.
   */
  private static Utility.FetcherFn bytesFetcher(List<Object> res, List<Map<String, Object>> sent) {
    int[] n = {-1};
    return (ctx, fullurl, fetchdef) -> {
      n[0]++;
      Map<String, Object> headers = new LinkedHashMap<>();
      if (fetchdef.get("headers") instanceof Map) {
        for (Map.Entry<String, Object> h : ((Map<String, Object>) fetchdef.get("headers")).entrySet()) {
          headers.put(h.getKey().toLowerCase(java.util.Locale.ROOT), String.valueOf(h.getValue()));
        }
      }
      Map<String, Object> record = new LinkedHashMap<>();
      record.put("headers", headers);
      record.put("body", sentText(fetchdef.get("body")));
      sent.add(record);

      Object entry = res.get(n[0] < res.size() ? n[0] : res.size() - 1);
      Map<String, Object> spec = entry instanceof Map ? (Map<String, Object>) entry : Map.of();
      Map<String, Object> answer = new LinkedHashMap<>();
      if (spec.get("headers") instanceof Map) {
        for (Map.Entry<String, Object> h : ((Map<String, Object>) spec.get("headers")).entrySet()) {
          answer.put(h.getKey().toLowerCase(java.util.Locale.ROOT), String.valueOf(h.getValue()));
        }
      }
      int status = spec.get("status") instanceof Number ? ((Number) spec.get("status")).intValue() : 200;
      String text = caseText(spec.get("body"));
      Object parsed = text.isBlank() ? null : Json.parseOrNull(text);

      Map<String, Object> out = new LinkedHashMap<>();
      out.put("status", status);
      out.put("statusText", status < 400 ? "OK" : "ERR");
      out.put("headers", answer);
      boolean raw = ctx != null && ctx.point != null && ctx.point.get("response") instanceof Map
          && "raw".equals(((Map<String, Object>) ctx.point.get("response")).get("kind"));
      if (raw && status < 300) {
        out.put("body", new java.io.ByteArrayInputStream(
            text.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
      }
      else {
        out.put("json", (Supplier<Object>) () -> parsed);
        out.put("body", text);
      }
      return out;
    };
  }

  private static Map<String, Object> mapOrNull(Object v) {
    return v instanceof Map ? (Map<String, Object>) v : null;
  }

  /**
   * A feature.binary case: one handle call on #SLOT1, and what it resolved
   * to, what it refused with, what the handle records, and what was sent.
   */
  private void runBinaryCase(Map<String, Object> kase, SlotRef ref) throws Exception {
    String label = String.valueOf(kase.get("name"));
    List<Map<String, Object>> sent = new ArrayList<>();
    List<Object> res = kase.get("res") instanceof List && !((List<Object>) kase.get("res")).isEmpty()
        ? (List<Object>) kase.get("res") : List.of(Map.of("status", 200, "body", ""));

    Map<String, Object> opts = new LinkedHashMap<>();
    if (kase.get("options") instanceof Map) {
      for (Map.Entry<String, Object> e : ((Map<String, Object>) kase.get("options")).entrySet()) {
        place(opts, e.getKey(), e.getValue(), false);
      }
    }
    place(opts, pathOf("test.active"), true, false);
    scripted(opts, kase.get("feature"));
    Map<String, Object> utility = new LinkedHashMap<>();
    utility.put("fetcher", bytesFetcher(res, sent));
    place(opts, pathOf("utility"), utility, true);
    ProjectNameSDK client = new ProjectNameSDK(opts);
    Entity ent = (Entity) ref.accessor.invoke(client, new Object[] {null});
    ent.data(new LinkedHashMap<>(ref.params));
    ent.match(new LinkedHashMap<>(ref.params));
    // By reflection: an SDK with no binary slot generates no handle class.
    Object handle = "".equals(ref.slot)
        ? ent.getClass().getMethod("binary").invoke(ent)
        : ent.getClass().getMethod("binary", String.class).invoke(ent, ref.slot);
    Map<String, Object> call = kase.get("slot") instanceof Map
        ? (Map<String, Object>) kase.get("slot") : Map.of();

    Object got = null;
    RuntimeException err = null;
    try {
      got = "put".equals(call.get("call"))
          ? handle.getClass().getMethod("put", Object.class, Map.class, Map.class)
              .invoke(handle, call.get("source"), mapOrNull(call.get("opts")), mapOrNull(call.get("ctrl")))
          : handle.getClass().getMethod("bytes", Map.class, Map.class)
              .invoke(handle, mapOrNull(call.get("opts")), mapOrNull(call.get("ctrl")));
    }
    catch (java.lang.reflect.InvocationTargetException e) {
      if (!(e.getCause() instanceof RuntimeException)) {
        throw e;
      }
      err = (RuntimeException) e.getCause();
    }

    Map<String, Object> out = kase.get("out") instanceof Map
        ? (Map<String, Object>) kase.get("out") : Map.of();
    if (null == out.get("err")) {
      if (null != err) {
        fail(label + ": failed unexpectedly: "
            + (err instanceof SdkError ? ((SdkError) err).code + " " : "") + err);
      }
    }
    else {
      assertNotNull(err, label + ": was expected to fail, and did not");
      Matcher status = Pattern.compile("^status:(\\d+)$").matcher(String.valueOf(out.get("err")));
      if (status.matches()) {
        assertEquals(Integer.valueOf(status.group(1)),
            err instanceof SdkError ? Integer.valueOf(((SdkError) err).status) : null,
            label + ": wrong status (" + err + ")");
      }
      else {
        assertEquals(out.get("err"), err instanceof SdkError ? ((SdkError) err).code : null,
            label + ": wrong error code (" + err + ")");
      }
    }
    if (null != out.get("bytes")) {
      assertEquals(caseText(out.get("bytes")), got instanceof byte[]
          ? new String((byte[]) got, java.nio.charset.StandardCharsets.UTF_8) : String.valueOf(got),
          label + ": bytes");
    }
    if (null != out.get("info")) {
      subset(handle.getClass().getMethod("info").invoke(handle), out.get("info"), label + ": info");
    }
    if (out.get("sent") instanceof Number) {
      assertEquals(((Number) out.get("sent")).intValue(), sent.size(), label + ": requests sent");
    }
    else if (null != out.get("sent")) {
      assertTrue(!sent.isEmpty(), label + ": nothing was sent");
      subset(sent.get(sent.size() - 1), out.get("sent"), label + ": sent");
    }
  }

  /**
   * One case: refused at construction, or its steps run against a client of
   * its options, then what it expects of the requests, the sink and, for a
   * feature section, the feature's own record.
   */
  private void runCase(Map<String, Object> kase, String label, Map<String, Op> byKey,
      String feature) throws Exception {
    if (kase.containsKey("refused")) {
      refusal(kase, label);
      return;
    }

    List<String> sent = java.util.Collections.synchronizedList(new ArrayList<>());
    List<Long> sentAt = java.util.Collections.synchronizedList(new ArrayList<>());
    List<Map<String, Object>> got = java.util.Collections.synchronizedList(new ArrayList<>());
    List<Object> sunk = java.util.Collections.synchronizedList(new ArrayList<>());
    List<String> xsent = java.util.Collections.synchronizedList(new ArrayList<>());
    List<Map<String, Object>> xgot = java.util.Collections.synchronizedList(new ArrayList<>());
    kase.put("feature", fromPageOne(sinks(kase.get("feature"), sunk)));
    Map<String, Object> exchange = mapOrNull(kase.get("exchange"));
    if (null != exchange) {
      Map<String, Object> options = new LinkedHashMap<>();
      Map<String, Object> given = mapOrNull(kase.get("options"));
      if (null != given) {
        options.putAll(given);
      }
      place(options, pathOf("system.fetch"), exchangeFetch(exchange.get("res"), xsent, xgot), true);
      kase.put("options", options);
    }
    ProjectNameSDK client = buildClient(kase, sent, sentAt, got);
    List<Map<String, Object>> schemes = declaredSchemes(client);

    // A case-level ctrl is one control object every step shares.
    Map<String, Object> shared = kase.get("ctrl") instanceof Map
        ? (Map<String, Object>) kase.get("ctrl") : null;
    List<Object> steps = kase.get("op") instanceof List
        ? (List<Object>) kase.get("op") : List.of();
    for (Object stepRaw : steps) {
      Map<String, Object> step = (Map<String, Object>) stepRaw;
      Op op = step.get("direct") instanceof Map ? DIRECT : byKey.get(step.get("op"));
      assertNotNull(op, label + ": no operation " + step.get("op"));
      Map<String, Object> ctrl = step.get("ctrl") instanceof Map
          ? new LinkedHashMap<>((Map<String, Object>) step.get("ctrl"))
          : null != shared ? shared : new LinkedHashMap<>();
      Object wanterr = step.get("err");

      for (Throwable err : calls(client, op, step, ctrl)) {
        if (null == err) {
          if (null != wanterr) {
            fail(label + ": " + step.get("op") + " was expected to fail, and did not");
          }
          continue;
        }
        assertNotNull(wanterr,
            label + ": " + step.get("op") + " failed unexpectedly: " + err);
        if (wanterr instanceof String) {
          // The CODE, not the message: makeError prefixes and humanises
          // the text, so matching it would pass on any error that
          // happened to mention the word.
          String code = err instanceof SdkError ? ((SdkError) err).code : null;
          assertEquals(wanterr, code, label + ": wrong error code (" + err + ")");
        }
      }
    }

    if (kase.get("pace") != null) {
      Map<String, Object> pace = (Map<String, Object>) kase.get("pace");
      long ms = ((Number) pace.get("ms")).longValue();
      int max = ((Number) pace.get("max")).intValue();
      int most = busiest(new ArrayList<>(sentAt), ms);
      assertTrue(most <= max,
          label + ": " + most + " requests within " + ms + " ms, want at most " + max);
    }

    if (kase.get("sent") != null) {
      checkSent(new ArrayList<>(sent), new ArrayList<>(got), kase.get("sent"), label, schemes);
    }
    if (null != exchange && exchange.get("sent") != null) {
      checkSent(new ArrayList<>(xsent), new ArrayList<>(xgot), exchange.get("sent"), label + ": exchange",
          schemes);
    }
    if (kase.get("sink") != null) {
      subset(new ArrayList<>(sunk), kase.get("sink"), label + ": sink");
    }
    if (null != feature) {
      subset(record(client, feature), kase.get("out"), label + ": _" + feature);
    }
  }

  // The binary section drives a slot's handle rather than an operation.
  private void runBinarySection(List<Object> cases, List<String> failed) {
    SlotRef ref = slotFor(buildClient(Map.of()));
    if (null == ref) {
      System.err.println("feature.binary: this SDK has no binary slot to drive");
      return;
    }
    Map<String, String> tokens = new LinkedHashMap<>();
    tokens.put("#SLOT1", ref.slot);
    tokens.put("#MEDIA", ref.media);
    int ran = 0;
    for (Object rawCase : cases) {
      if (lacksOption(rawCase, String.valueOf(((Map<String, Object>) rawCase).get("name")))) {
        continue;
      }
      Map<String, Object> kase =
          (Map<String, Object>) resolve(translated((Map<String, Object>) rawCase), tokens);
      String label = String.valueOf(kase.get("name"));
      ran++;
      try {
        runBinaryCase(kase, ref);
      }
      catch (java.lang.reflect.InvocationTargetException e) {
        String msg = String.valueOf(e.getCause());
        failed.add(label + ": " + msg);
      }
      catch (AssertionError | Exception e) {
        String msg = String.valueOf(e.getMessage());
        failed.add(msg.startsWith(label) ? msg : label + ": " + msg);
      }
    }
    if (0 == ran) {
      inert("feature.binary");
      return;
    }
    System.err.println(String.format("feature.binary: ran %d of %d case(s) against slot %s",
        ran, cases.size(), RunnerSupport.jsonStr(ref.slot)));
  }

  @Test
  public void corpusCarriesAFeatureSection() {
    // A corpus with no `feature` section is a SKIP, not a failure. Each
    // project carries its OWN materialised copy of .sdk/test/test.json, so a
    // project scaffolded before the section existed legitimately has no cases
    // to run - and a hard assertion here turned that into a red suite in every
    // SDK on the fleet, for a corpus the project had simply not re-pulled yet.
    // The strict check belongs where the corpus is CONTROLLED: sdkgen's own
    // end-to-end lane supplies one and requires the cases to actually run.
    assumeTrue(null != corpus().get("feature"),
        "this project's test.json has no `feature` section - re-scaffold the "
            + "project with the current create-sdkgen to add it");
    assertNotNull(corpus().get("feature"));
  }

  // With every operation needing an argument there is nothing to drive:
  // skip and say so, as the clean test does, rather than fail.
  @Test
  public void sdkHasAnOperationTheCorpusCanDrive() {
    org.junit.jupiter.api.Assumptions.assumeTrue(0 < actingOps(List.of()).size(),
        "no declared operation completes against a plain 200 with no arguments (each needs a path parameter or a body); nothing for the corpus to drive");
  }

  @Test
  public void featureCorpus() throws Exception {
    Map<String, Object> features =
        (Map<String, Object>) corpus().getOrDefault("feature", Map.of());

    // Skip rather than run vacuously: with no section this asserts nothing,
    // and a test that passes having checked nothing is the false green the
    // corpus exists to prevent.
    assumeTrue(!features.isEmpty(),
        "this project's test.json has no `feature` section - re-scaffold the "
            + "project with the current create-sdkgen to add it");

    List<String> failed = new ArrayList<>();
    Map<String, Boolean> have = new LinkedHashMap<>();
    for (String name : new TreeMap<>(features).keySet()) {
      Object sectionRaw = features.get(name);
      if (!(sectionRaw instanceof Map)) {
        continue;
      }
      Map<String, Object> section = (Map<String, Object>) sectionRaw;

      Object basic = section.get("basic");
      List<Object> cases = basic instanceof Map
          ? (List<Object>) ((Map<String, Object>) basic).getOrDefault("set", List.of())
          : List.of();
      assertTrue(0 < cases.size(),
          "corpus section feature." + name + " ran ZERO cases - a renamed "
              + "section or an emptied fixture must fail loudly");

      if (!FeatureHarness.fhHasFeature(name)) {
        // The one line every runner prints for an inert section.
        System.err.println(String.format(
            "feature.%s: inert (this SDK does not generate the feature)", name));
        continue;
      }

      if ("binary".equals(name)) {
        runBinarySection(cases, failed);
        continue;
      }

      Map<String, Op> byKey = new LinkedHashMap<>();
      Map<Boolean, Pair> pairs = new LinkedHashMap<>();
      Object[] action = usableAction();
      Object[] alt = usableAlt();
      for (Object[] found : java.util.Arrays.asList(action, alt)) {
        if (null != found) {
          byKey.put(((Op) found[0]).key, (Op) found[0]);
        }
      }

      List<Op> usable = actingOps(List.of(name));
      Acts acts = actsOn(List.of(name));
      List<String> actedOn = new ArrayList<>();
      for (List<List<Object>> lists : List.of(acts.ops(), acts.methods())) {
        lists.forEach((list) -> list.forEach((act) -> actedOn.add(String.valueOf(act))));
      }
      if (usable.isEmpty() && !actedOn.isEmpty()) {
        System.err.println(String.format(
            "feature.%s: inert (this SDK has no usable operation the feature acts on: %s%s%s)",
            name, String.join(", ", actedOn), acts.numbered() ? ", by page number" : "",
            acts.whole() ? ", answered with the records alone" : ""));
        continue;
      }

      ProjectNameSDK probe = buildClient(Map.of());
      int ran = 0;
      for (Object rawCase : cases) {
        String rawName = rawCase instanceof Map
            ? String.valueOf(((Map<String, Object>) rawCase).get("name")) : "";
        String unmet = requiredLacking(probe, rawCase);
        if (null != unmet) {
          System.err.println(String.format(
              "skip \"%s\": needs %s, which this SDK does not have", rawName, unmet));
          continue;
        }
        int need = tokensUsed(rawCase);
        List<String> acting = new ArrayList<>(List.of(name));
        acting.addAll(featuresOf(rawCase));
        List<Op> ops = actingOps(acting);
        if (need > ops.size()) {
          System.err.println(String.format(
              "skip \"%s\": needs %d operation(s) its features act on, this SDK offers %d",
              rawName, need, ops.size()));
          continue;
        }
        for (Op o : ops) {
          byKey.put(o.key, o);
        }

        boolean cached = acting.contains("cache");
        Pair pair = null;
        Op item = null;
        Op other = null;
        List<String> roles = Pattern.compile("#(READ|WRITE|ITEM|OTHER)\\b")
            .matcher(String.valueOf(rawCase)).results().map((role) -> role.group(1)).toList();
        if (!roles.isEmpty()) {
          if (!pairs.containsKey(cached)) {
            pairs.put(cached, usablePair(cached));
          }
          pair = pairs.get(cached);
          if (null == pair) {
            System.err.println(String.format(
                "skip \"%s\": needs a read and a write of one entity%s, this SDK offers none",
                rawName, cached ? " that drops it from a cache" : ""));
            continue;
          }
          item = pair.item();
          other = roles.contains("OTHER") ? usableOther(pair, actsOn(acting), cached) : null;
          for (Op o : java.util.Arrays.asList(pair.read().op(), pair.write().op(), item, other)) {
            if (null != o) {
              byKey.put(o.key, o);
            }
          }
        }

        Map<String, Object> optional = new LinkedHashMap<>();
        optional.put("#ITEM", item);
        optional.put("#OTHER", other);
        optional.put("#ACTION", action);
        optional.put("#ACTNAME", action);
        optional.put("#ALT", alt);
        optional.put("#ACCEPT", alt);
        Object format = rawCase instanceof Map ? ((Map<String, Object>) rawCase).get("format") : null;
        Map<String, String> schemes = schemeTokens(probe, format);
        for (String tok : SCHEME_TOKENS) {
          optional.put(tok, schemes.get(tok));
        }
        String lacking = null;
        for (Map.Entry<String, Object> tok : optional.entrySet()) {
          if (null == tok.getValue()
              && String.valueOf(rawCase).matches("(?s).*" + tok.getKey() + "\\b.*")) {
            lacking = tok.getKey();
            break;
          }
        }
        if (null != lacking) {
          System.err.println(String.format(
              "skip \"%s\": needs %s, which this SDK cannot drive", rawName, lacking));
          continue;
        }
        Object[] credential = credentialOptions(probe,
            ((Map<String, Object>) rawCase).get("credential"), schemes);
        if (null != credential[1]) {
          System.err.println(String.format(
              "skip \"%s\": needs %s, which this SDK cannot drive", rawName, credential[1]));
          continue;
        }
        Map<String, Object> given =
            credentialed((Map<String, Object>) rawCase, (Map<String, Object>) credential[0]);

        String missing = missingFeature(given, have);
        if (null != missing) {
          System.err.println(String.format(
              "skip \"%s\": needs the %s feature, which this SDK does not generate",
              rawName, missing));
          continue;
        }
        if (lacksOption(given, rawName)) {
          continue;
        }

        Map<String, String> tokens = new LinkedHashMap<>();
        for (int i = 0; i < need; i++) {
          tokens.put("#OP" + (i + 1), ops.get(i).key);
        }
        if (null != pair) {
          tokens.put("#READ", pair.read().op().key);
          tokens.put("#WRITE", pair.write().op().key);
          if (null != item) {
            tokens.put("#ITEM", item.key);
          }
          if (null != other) {
            tokens.put("#OTHER", other.key);
          }
        }
        if (null != action) {
          tokens.put("#ACTION", ((Op) action[0]).key);
          tokens.put("#ACTNAME", (String) action[1]);
        }
        if (null != alt) {
          tokens.put("#ALT", ((Op) alt[0]).key);
          tokens.put("#ACCEPT", (String) alt[1]);
        }
        tokens.putAll(schemes);
        Map<String, Object> kase = (Map<String, Object>) resolve(translated(given), tokens);
        String label = String.valueOf(kase.get("name"));
        ran++;

        // Every failing case is reported, not only the first.
        try {
          runCase(kase, label, byKey, name);
        }
        catch (AssertionError | Exception e) {
          String msg = String.valueOf(e.getMessage());
          failed.add(msg.startsWith(label) ? msg : label + ": " + msg);
        }
      }

      // A section whose every case composes a feature this SDK does not
      // generate is inert, as one naming such a feature is.
      if (0 == ran) {
        java.util.TreeSet<String> absent = new java.util.TreeSet<>();
        boolean inert = !cases.isEmpty();
        for (Object rawCase : cases) {
          String missing = missingFeature(rawCase, have);
          if (null == missing) {
            inert = false;
            break;
          }
          absent.add(missing);
        }
        if (inert) {
          System.err.println(String.format(
              "feature.%s: inert (every case needs a feature this SDK does not generate: %s)",
              name, String.join(", ", absent)));
          continue;
        }
        inert("feature." + name);
        continue;
      }

      // Say how many ran. A partial run is legitimate (an SDK with one
      // operation skips the cases needing two) but it should be visible
      // rather than inferred from a green tick.
      System.err.println(String.format(
          "feature.%s: ran %d of %d case(s) against %d operation(s)",
          name, ran, cases.size(), usable.size()));
    }

    if (!failed.isEmpty()) {
      fail(failed.size() + " feature corpus case(s) failed:\n  " + String.join("\n  ", failed));
    }
  }

  // #WAS and #NOW: a former path of one option alone, and the path that option
  // is set at now; #RETIRED: an option that is retired; #REQUIRED: a required
  // one that a test client, which is refused for none, starts without. Each is
  // one a case's options can hold: none is in the feature or utility map, which
  // its client is given whole.
  private static Map<String, String> optionTokens() {
    List<String> ids = new ArrayList<>(Option.OPTION.keySet());
    Collections.sort(ids);
    List<String> whole = List.of(pathOf("feature"), pathOf("utility"));
    java.util.function.Predicate<String> held = (path) ->
        whole.stream().noneMatch((at) -> path.equals(at) || path.startsWith(at + "."));
    java.util.function.Predicate<String> sole = (path) -> held.test(path)
        && 1 == ids.stream().map(Option.OPTION::get)
            .filter((e) -> e.active() && e.was().contains(path)).count();
    Map<String, Object> start = ProjectNameSDK.testSDK().options();
    Map<String, String> tokens = new LinkedHashMap<>();
    for (String id : ids) {
      OptionEntry entry = Option.OPTION.get(id);
      if (!tokens.containsKey("#WAS") && entry.active() && held.test(entry.path())) {
        for (String was : entry.was()) {
          if (sole.test(was)) {
            tokens.put("#WAS", was);
            tokens.put("#NOW", entry.path());
            break;
          }
        }
      }
      if (!tokens.containsKey("#RETIRED") && null != entry.retired() && held.test(entry.path())) {
        tokens.put("#RETIRED", entry.path());
      }
      if (!tokens.containsKey("#REQUIRED") && entry.active() && entry.required()
          && null == entry.feature() && held.test(entry.path())
          && List.of("", "null").contains(String.valueOf(valueAt(start, entry.path())))) {
        tokens.put("#REQUIRED", entry.path());
      }
    }
    return tokens;
  }

  @Test
  public void corpusCarriesAnOptionSection() {
    assumeTrue(null != corpus().get("option"),
        "this project's test.json has no `option` section - re-scaffold the "
            + "project with the current create-sdkgen to add it");
    assertNotNull(corpus().get("option"));
  }

  // A case needing an option this SDK does not have (#WAS, #RETIRED,
  // #REQUIRED) skips by name, and a section whose every case does is inert.
  @Test
  public void optionCorpus() throws Exception {
    Map<String, Object> sections =
        (Map<String, Object>) corpus().getOrDefault("option", Map.of());
    assumeTrue(!sections.isEmpty(),
        "this project's test.json has no `option` section - re-scaffold the "
            + "project with the current create-sdkgen to add it");

    Map<String, String> options = optionTokens();
    ProjectNameSDK probe = buildClient(Map.of());
    Map<String, Boolean> have = new LinkedHashMap<>();
    List<String> failed = new ArrayList<>();
    for (String name : new TreeMap<>(sections).keySet()) {
      Object basic = sections.get(name) instanceof Map
          ? ((Map<String, Object>) sections.get(name)).get("basic") : null;
      List<Object> cases = basic instanceof Map
          ? (List<Object>) ((Map<String, Object>) basic).getOrDefault("set", List.of())
          : List.of();
      assertTrue(0 < cases.size(), "corpus section option." + name + " ran ZERO cases");

      int ran = 0;
      List<String> lacking = new ArrayList<>();
      for (Object rawCase : cases) {
        Map<String, Object> raw = (Map<String, Object>) rawCase;
        String rawName = String.valueOf(raw.get("name"));
        String unmet = requiredLacking(probe, raw);
        if (null != unmet) {
          System.err.println(String.format(
              "skip \"%s\": needs %s, which this SDK does not have", rawName, unmet));
          continue;
        }
        String text = RunnerSupport.jsonStr(raw);
        String absent = null;
        for (String tok : List.of("#WAS", "#NOW", "#RETIRED", "#REQUIRED")) {
          if (null == options.get(tok) && Pattern.compile(tok + "\\b").matcher(text).find()) {
            absent = tok;
            break;
          }
        }
        if (null != absent) {
          System.err.println(String.format(
              "skip \"%s\": needs %s, which this SDK does not have", rawName, absent));
          lacking.add(absent);
          continue;
        }
        Map<String, String> schemes = schemeTokens(probe, raw.get("format"));
        String undriven = null;
        for (String tok : SCHEME_TOKENS) {
          if (!schemes.containsKey(tok) && Pattern.compile(tok + "\\b").matcher(text).find()) {
            undriven = tok;
            break;
          }
        }
        Object[] credential = credentialOptions(probe, raw.get("credential"), schemes);
        if (null == undriven) {
          undriven = (String) credential[1];
        }
        if (null != undriven) {
          System.err.println(String.format(
              "skip \"%s\": needs %s, which this SDK cannot drive", rawName, undriven));
          continue;
        }
        Map<String, Object> given = credentialed(raw, (Map<String, Object>) credential[0]);
        int need = tokensUsed(raw);
        List<Op> ops = actingOps(featuresOf(raw));
        if (need > ops.size()) {
          System.err.println(String.format(
              "skip \"%s\": needs %d operation(s) its features act on, this SDK offers %d",
              rawName, need, ops.size()));
          continue;
        }
        String missing = missingFeature(given, have);
        if (null != missing) {
          System.err.println(String.format(
              "skip \"%s\": needs the %s feature, which this SDK does not generate",
              rawName, missing));
          continue;
        }
        if (lacksOption(given, rawName)) {
          continue;
        }

        Map<String, String> tokens = new LinkedHashMap<>(options);
        tokens.putAll(schemes);
        Map<String, Op> byKey = new LinkedHashMap<>();
        for (int i = 0; i < need; i++) {
          tokens.put("#OP" + (i + 1), ops.get(i).key);
          byKey.put(ops.get(i).key, ops.get(i));
        }
        Map<String, Object> kase = (Map<String, Object>) resolve(translated(given), tokens);
        String label = String.valueOf(kase.get("name"));
        ran++;
        try {
          runCase(kase, label, byKey, null);
        }
        catch (AssertionError | Exception e) {
          String msg = String.valueOf(e.getMessage());
          failed.add(msg.startsWith(label) ? msg : label + ": " + msg);
        }
      }

      if (0 == ran && lacking.size() == cases.size()) {
        System.err.println(String.format(
            "option.%s: inert (every case needs an option this SDK does not have: %s)",
            name, String.join(", ", new TreeSet<>(lacking))));
        continue;
      }
      if (0 == ran) {
        inert("option." + name);
        continue;
      }
      System.err.println(String.format("option.%s: ran %d of %d case(s)", name, ran, cases.size()));
    }

    if (!failed.isEmpty()) {
      fail(failed.size() + " option corpus case(s) failed:\n  " + String.join("\n  ", failed));
    }
  }
}
