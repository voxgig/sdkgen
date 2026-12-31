package JAVAPACKAGE.sdktest;

// Shared test-runner SUPPORT (vendor-tag rollout): env overrides, the
// sdk-test-control.json skip machinery, live pacing, the
// SDKREL/.sdk/test/test.json spec loader, ctx/entity conversion helpers, and
// the canon/jsonStr comparison helpers the feature tests use. The corpus
// ENGINE that used to live beside them (runset/matchDeep/matchString) is
// retired: both corpora now run on the vendored omni runner through
// OmniResolver.java. The class name is unchanged so the emitted
// TestEntity/TestDirect call sites (RunnerSupport.skipReason,
// RunnerSupport.envOverride, ...) need no churn.

import java.lang.reflect.Method;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.TreeMap;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.Feature;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.OptionEntry;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Json;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
public final class RunnerSupport {

  private RunnerSupport() {}

  // A file flow's content: k = (seed + 7 * floor(i / 2)) mod n; bytes take
  // k (n = 256), text takes the character 32 + k, or a line feed at k = 95 (n = 96).
  public static Object fileContent(String content, int size, int seed) {
    boolean text = "text".equals(content);
    int n = text ? 96 : 256;
    byte[] bytes = new byte[size];
    StringBuilder chars = new StringBuilder(size);
    for (int i = 0; i < size; i++) {
      int k = (seed + 7 * (i / 2)) % n;
      bytes[i] = (byte) k;
      chars.append(95 == k ? '\n' : (char) (32 + k));
    }
    return text ? chars.toString() : bytes;
  }

  private static boolean envLocalLoaded = false;
  private static final Map<String, String> envLocal = new LinkedHashMap<>();

  private static Map<String, Object> cachedTestControl;
  private static Map<String, Object> cachedTestSpec;

  // loadEnvLocal reads SDKREL/.env.local (if present) into an overlay map
  // consulted by getenv(); real environment variables win.
  public static synchronized void loadEnvLocal() {
    if (envLocalLoaded) {
      return;
    }
    envLocalLoaded = true;
    try {
      String data = Files.readString(Path.of("SDKREL", ".env.local"));
      for (String line : data.split("\n")) {
        line = line.trim();
        if (line.isEmpty() || line.startsWith("#")) {
          continue;
        }
        int eq = line.indexOf('=');
        if (eq > 0) {
          envLocal.put(line.substring(0, eq).trim(), line.substring(eq + 1).trim());
        }
      }
    }
    catch (Exception e) {
      // absent .env.local is fine
    }
  }

  public static String getenv(String key) {
    String v = System.getenv(key);
    if (v != null && !v.isEmpty()) {
      return v;
    }
    return envLocal.get(key);
  }

  public static Map<String, Object> envOverride(Map<String, Object> m) {
    if ("TRUE".equals(getenv("PROJECTENV_TEST_LIVE"))
        || "TRUE".equals(getenv("PROJECTENV_TEST_OVERRIDE"))) {
      for (String key : new ArrayList<>(m.keySet())) {
        String envval = getenv(key);
        if (envval != null && !envval.isEmpty()) {
          envval = envval.trim();
          if (envval.startsWith("{")) {
            Object parsed = Json.parseOrNull(envval);
            if (parsed != null) {
              m.put(key, parsed);
              continue;
            }
          }
          m.put(key, envval);
        }
      }
    }

    String explain = getenv("PROJECTENV_TEST_EXPLAIN");
    if (explain != null && !explain.isEmpty()) {
      m.put("PROJECTENV_TEST_EXPLAIN", explain);
    }

    return m;
  }

  public static class EntityTestSetup {
    public ProjectNameSDK client;
    public Map<String, Object> data;
    public Map<String, Object> idmap;
    public Map<String, Object> env;
    public boolean explain;
    public boolean live;
    public boolean syntheticOnly;
    public long now;
  }

  // loadTestControl reads test/sdk-test-control.json; caches after first
  // read. Returns an empty-skip default if the file is missing or invalid
  // so tests never crash on a bad config.
  public static synchronized Map<String, Object> loadTestControl() {
    if (cachedTestControl != null) {
      return cachedTestControl;
    }
    Map<String, Object> def = (Map<String, Object>) Json.parse(
        "{\"version\":1,\"test\":{\"skip\":{"
        + "\"live\":{\"direct\":[],\"entityOp\":[]},"
        + "\"unit\":{\"direct\":[],\"entityOp\":[]}}}}");
    try {
      String data = Files.readString(Path.of("test", "sdk-test-control.json"));
      Object parsed = Json.parseOrNull(data);
      cachedTestControl = parsed instanceof Map ? (Map<String, Object>) parsed : def;
    }
    catch (Exception e) {
      cachedTestControl = def;
    }
    return cachedTestControl;
  }

  // skipReason checks sdk-test-control.json for a skip entry. Returns the
  // reason ("" when none given) or null when not skipped.
  public static String skipReason(String kind, String name, String mode) {
    Map<String, Object> ctrl = loadTestControl();
    Map<String, Object> test = Helpers.toMapAny(ctrl.get("test"));
    if (test == null) {
      return null;
    }
    Map<String, Object> skip = Helpers.toMapAny(test.get("skip"));
    if (skip == null) {
      return null;
    }
    Map<String, Object> modeMap = Helpers.toMapAny(skip.get(mode));
    if (modeMap == null) {
      return null;
    }
    Object itemsRaw = modeMap.get(kind);
    if (!(itemsRaw instanceof List)) {
      return null;
    }
    for (Object raw : (List<Object>) itemsRaw) {
      Map<String, Object> item = Helpers.toMapAny(raw);
      if (item == null) {
        continue;
      }
      String reason = item.get("reason") instanceof String
          ? (String) item.get("reason") : "";
      if ("direct".equals(kind) && name.equals(item.get("test"))) {
        return reason;
      }
      if ("entityOp".equals(kind)) {
        Object ent = item.get("entity");
        Object op = item.get("op");
        if (name.equals(ent + "." + op)) {
          return reason;
        }
      }
    }
    return null;
  }

  // liveClientOptions returns the extra SDK options every LIVE client is
  // constructed with, from sdk-test-control.json `test.client.options`.
  //
  // The generated live client knows two things: the base URL (from the
  // spec) and the credential (from the environment). Everything else about
  // how a particular API wants to be talked to - which features to switch
  // on, and with what settings - is a property of THAT API, known to the
  // project and to nothing in the toolchain.
  //
  // Merged UNDER the generated fields, so the suite's own base/apikey/server
  // values win: this ADDS to the live client, it does not redirect it.
  //
  // That contract is enforced HERE rather than left to each merge site: the
  // generated map only names a field when the model calls for one, so a
  // "base" in this block would face no competing value and would silently
  // redirect the whole suite - credential included - to another host.
  private static final List<String> LIVE_RESERVED = List.of(
      "base", "prefix", "suffix", "server", "apikey", "secret");

  public static Map<String, Object> liveClientOptions() {
    Map<String, Object> ctrl = loadTestControl();
    Map<String, Object> test = Helpers.toMapAny(ctrl.get("test"));
    if (test == null) {
      return new LinkedHashMap<>();
    }
    Map<String, Object> client = Helpers.toMapAny(test.get("client"));
    if (client == null) {
      return new LinkedHashMap<>();
    }
    Map<String, Object> opts = Helpers.toMapAny(client.get("options"));
    if (opts == null) {
      return new LinkedHashMap<>();
    }

    Map<String, Object> out = new LinkedHashMap<>();
    for (Map.Entry<String, Object> e : opts.entrySet()) {
      if (!LIVE_RESERVED.contains(e.getKey())) {
        out.put(e.getKey(), e.getValue());
      }
    }
    return out;
  }

  // liveDelayMs returns the configured per-test live delay in ms; default 500.
  public static int liveDelayMs() {
    Map<String, Object> ctrl = loadTestControl();
    Map<String, Object> test = Helpers.toMapAny(ctrl.get("test"));
    if (test == null) {
      return 500;
    }
    Map<String, Object> live = Helpers.toMapAny(test.get("live"));
    if (live == null) {
      return 500;
    }
    Object v = live.get("delayMs");
    if (v instanceof Number && ((Number) v).intValue() >= 0) {
      return ((Number) v).intValue();
    }
    return 500;
  }

  public static synchronized Map<String, Object> loadTestSpec() {
    if (cachedTestSpec != null) {
      return cachedTestSpec;
    }
    try {
      String data = Files.readString(Path.of("SDKREL", ".sdk", "test", "test.json"));
      cachedTestSpec = (Map<String, Object>) Json.parse(data);
    }
    catch (Exception e) {
      throw new AssertionError("Failed to load test.json: " + e.getMessage(), e);
    }
    return cachedTestSpec;
  }

  public static Map<String, Object> getSpec(Map<String, Object> spec, String... keys) {
    Object cur = spec;
    for (String key : keys) {
      if (cur instanceof Map) {
        cur = ((Map<String, Object>) cur).get(key);
      }
      else {
        return null;
      }
    }
    return Helpers.toMapAny(cur);
  }

  public static String jsonStr(Object val) {
    try {
      return Struct.jsonify(val);
    }
    catch (RuntimeException e) {
      return String.valueOf(val);
    }
  }

  // canon: numbers collapse to Long/Double, maps to sorted TreeMap, so
  // deep-equality ignores numeric-type and key-order differences.
  static Object canon(Object v) {
    if (v == null) {
      return null;
    }
    if (v instanceof Number) {
      double d = ((Number) v).doubleValue();
      if (Double.isFinite(d) && Math.floor(d) == d) {
        return (long) d;
      }
      return d;
    }
    if (v instanceof Boolean || v instanceof String) {
      return v;
    }
    if (v instanceof Map) {
      Map<String, Object> out = new TreeMap<>();
      for (Map.Entry<?, ?> e : ((Map<?, ?>) v).entrySet()) {
        out.put(Objects.toString(e.getKey(), ""), canon(e.getValue()));
      }
      return out;
    }
    if (v instanceof List) {
      List<Object> out = new ArrayList<>();
      for (Object x : (List<Object>) v) {
        out.add(canon(x));
      }
      return out;
    }
    return String.valueOf(v);
  }

  // makeCtxFromMap creates a Context from a JSON test entry's ctx or args map.
  public static Context makeCtxFromMap(Map<String, Object> ctxmap,
      ProjectNameSDK client, Utility utility) {

    if (ctxmap == null) {
      ctxmap = new LinkedHashMap<>();
    }

    Context ctx = new Context(ctxmap, null);

    if (client != null) {
      ctx.client = client;
      ctx.utility = utility;
    }
    if (ctx.options == null && client != null) {
      ctx.options = client.options();
    }

    // Handle spec from JSON map (Context expects Spec, but JSON gives map).
    Map<String, Object> specMap = Helpers.toMapAny(ctxmap.get("spec"));
    if (specMap != null) {
      ctx.spec = new Spec(specMap);
    }

    // Handle result from JSON map.
    Map<String, Object> resMap = Helpers.toMapAny(ctxmap.get("result"));
    if (resMap != null) {
      ctx.result = new Result(resMap);
      Map<String, Object> errMap = Helpers.toMapAny(resMap.get("err"));
      if (errMap != null && errMap.get("message") instanceof String) {
        ctx.result.err = new SdkError("", (String) errMap.get("message"), null);
      }
    }

    // Handle response from JSON map.
    Map<String, Object> respMap = Helpers.toMapAny(ctxmap.get("response"));
    if (respMap != null) {
      ctx.response = new Response(respMap);
      final Object body = respMap.get("body");
      if (body != null) {
        ctx.response.jsonFunc = (Supplier<Object>) () -> body;
      }
      Map<String, Object> headers = Helpers.toMapAny(respMap.get("headers"));
      if (headers != null) {
        Map<String, Object> lowerHeaders = new LinkedHashMap<>();
        for (Map.Entry<String, Object> h : headers.entrySet()) {
          lowerHeaders.put(h.getKey().toLowerCase(Locale.ROOT), h.getValue());
        }
        ctx.response.headers = lowerHeaders;
      }
    }

    return ctx;
  }

  public static void fixctx(Context ctx, ProjectNameSDK client) {
    if (ctx != null && ctx.client != null && ctx.options == null) {
      ctx.options = ctx.client.options();
    }
  }

  // errFromMap creates an error from a JSON map {"message": "...", "code": "..."}
  public static RuntimeException errFromMap(Map<String, Object> m) {
    if (m == null) {
      return null;
    }
    String msg = m.get("message") instanceof String ? (String) m.get("message") : "";
    if ("".equals(msg)) {
      return null;
    }
    String code = m.get("code") instanceof String ? (String) m.get("code") : "";
    return new SdkError(code, msg, null);
  }

  // A live check that did not pass, as main.kit.test.live.strict decides:
  // strict fails the test, lenient skips it with the same reason.
  public static void liveMiss(boolean strict, String reason) {
    if (strict) {
      org.junit.jupiter.api.Assertions.fail(reason);
    }
    org.junit.jupiter.api.Assumptions.abort(reason);
  }

  // An account holding no record for the test to read skips either way.
  public static void liveEmpty(String reason) {
    org.junit.jupiter.api.Assumptions.abort(reason);
  }

  // A live list response's records: the body, or the first list an
  // envelope holds.
  public static List<Object> liveList(Object data) {
    if (data instanceof List) {
      return (List<Object>) data;
    }
    if (data instanceof Map) {
      for (Object value : new TreeMap<>((Map<String, Object>) data).values()) {
        if (value instanceof List) {
          return (List<Object>) value;
        }
      }
    }
    return null;
  }

  // A live response for a message: the SDK's error, or else its status and
  // content type, never its body.
  public static String liveDescribe(Map<String, Object> result) {
    if (result == null) {
      return "no response";
    }
    Object err = result.get("err");
    if (err instanceof Throwable) {
      return ((Throwable) err).getMessage();
    }
    if (err != null) {
      return String.valueOf(err);
    }
    String out = "HTTP " + result.get("status");
    if (result.get("headers") instanceof Map) {
      for (Map.Entry<String, Object> e : ((Map<String, Object>) result.get("headers")).entrySet()) {
        if ("content-type".equalsIgnoreCase(e.getKey()) && e.getValue() != null) {
          out += " " + String.valueOf(e.getValue()).split(";")[0].trim();
        }
      }
    }
    return out;
  }

  // The record a create-less flow reads live: the first its list returns,
  // put where the flow reads the fixture's existing records. A record with
  // no value in the identity field takes the fallback identity.
  public static void liveExisting(Map<String, Object> data, boolean strict, String name,
      String field, Object fallback, Supplier<Object> list) {
    Object found = null;
    try {
      found = list.get();
    }
    catch (RuntimeException e) {
      liveMiss(strict, "Live list discovery failed: " + e.getMessage());
    }
    if (!(found instanceof List)) {
      liveMiss(strict, "Live list discovery returned no list");
    }
    List<Object> items = (List<Object>) found;
    if (items.isEmpty()) {
      liveEmpty("The account has no " + name + " record to load");
    }
    Object first = items.get(0);
    Object record = first instanceof Entity ? ((Entity) first).data() : first;
    Map<String, Object> fields = Helpers.toMapAny(record);
    if (fields == null || fields.get(field) == null) {
      if (fallback == null) {
        liveMiss(strict, "Live entity test blocked: the listed " + name + " record has no " + field
            + ", and neither *_ENTID nor the load route's example gives one");
      }
      Map<String, Object> filled = new LinkedHashMap<>();
      if (fields != null) {
        filled.putAll(fields);
      }
      filled.put(field, fallback);
      record = filled;
    }
    Object existing = data.get("existing");
    if (!(existing instanceof Map)) {
      existing = new LinkedHashMap<String, Object>();
      data.put("existing", existing);
    }
    Map<String, Object> holder = new LinkedHashMap<>();
    holder.put("live01", record);
    ((Map<String, Object>) existing).put(name, holder);
  }

  // Identities compared by their string forms: a route parameter's
  // value is a string where the record may hold a number.
  public static boolean liveSameId(Object a, Object b) {
    if (a == null || b == null) {
      return a == null && b == null;
    }
    return liveIdString(a).equals(liveIdString(b));
  }

  private static String liveIdString(Object v) {
    if (v instanceof Double || v instanceof Float) {
      double d = ((Number) v).doubleValue();
      if (!Double.isInfinite(d) && d == Math.rint(d) && Math.abs(d) < 9.0e15) {
        return Long.toString((long) d);
      }
    }
    return String.valueOf(v);
  }

  // Sleeps test.live.delayMs before a live request.
  public static void livePace() {
    try {
      Thread.sleep(liveDelayMs());
    }
    catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  // In a lenient live run a failing check skips, observing the live API.
  public static void liveObserve(Throwable err, boolean live, boolean strict) {
    if (strict || !live || err instanceof org.opentest4j.TestAbortedException) {
      RunnerSupport.<RuntimeException>rethrow(err);
    }
    org.junit.jupiter.api.Assumptions.abort(
        "live run, main.kit.test.live.strict is false: " + err.getMessage());
  }

  private static <T extends Throwable> void rethrow(Throwable err) throws T {
    throw (T) err;
  }

  // entityListToData extracts data maps from a list of Entity objects.
  public static List<Object> entityListToData(List<Object> list) {
    List<Object> out = new ArrayList<>();
    if (list == null) {
      return out;
    }
    for (Object item : list) {
      if (item instanceof Entity) {
        Map<String, Object> dm = Helpers.toMapAny(((Entity) item).data());
        if (dm != null) {
          out.add(dm);
        }
      }
      else if (item instanceof Map) {
        out.add(item);
      }
    }
    return out;
  }

  // Each option the model sets elsewhere than the generator: from where, to where.
  private static final List<String[]> TO_PATH = moves(false);
  private static final List<String[]> TO_HOME = moves(true);

  private static List<String[]> moves(boolean back) {
    List<OptionEntry> entries = new ArrayList<>(Option.OPTION.values());
    entries.sort(Comparator.comparingInt(OptionEntry::slot));
    List<String[]> out = new ArrayList<>();
    for (OptionEntry entry : entries) {
      if (null != entry.home()) {
        out.add(back ? new String[] {entry.path(), entry.home()}
            : new String[] {entry.home(), entry.path()});
      }
    }
    out.sort((a, b) -> b[0].split("\\.").length - a[0].split("\\.").length);
    return out;
  }

  // Options a test writes at the generator's paths, at this SDK's model paths,
  // with each one this SDK requires that the test leaves out.
  public static Map<String, Object> atPath(Map<String, Object> opts) {
    return filled(cleared(asGiven(opts)));
  }

  // The same with nothing added: for a test whose subject is an option left out.
  public static Map<String, Object> asGiven(Map<String, Object> opts) {
    return moved(opts, TO_PATH);
  }

  // Options this SDK hands back, where the generator sets them.
  public static Map<String, Object> atHome(Map<String, Object> opts) {
    return moved(opts, TO_HOME);
  }

  // One option of the table, by its id.
  private record Opt(String id, OptionEntry entry) {}

  // The option ids the first set binds, a key or user slot before a secret.
  private static final List<String> SLOTS = List.of("key", "token", "user", "id", "pass", "secret");

  private static final List<String> BOUND = firstBound();

  private static List<String> firstBound() {
    List<Map<String, Object>> sets = sets();
    return sets.isEmpty() ? slotIds(schemeAt(0)) : setIds(sets.get(0));
  }

  // Each option in slot order.
  private static final List<Opt> ENTRIES = optionEntries();

  // Each option by its id, and each active one by each path it was set at. A
  // former path several options list names the one the first scheme binds, else
  // the first.
  private static final Map<String, Opt> BY_NAME = optionNames();

  private static final List<String> NAMES = new ArrayList<>(new TreeMap<>(BY_NAME).keySet());

  // The earlier names a message can quote: camel-cased or dotted, never a word.
  private static final List<String> QUOTED = quotedNames();

  // A feature's option by the key its source reads, where no id or former path names it.
  private static final Map<String, String> BY_KEY = featureKeys();

  private static List<Opt> optionEntries() {
    List<Opt> out = new ArrayList<>();
    for (Map.Entry<String, OptionEntry> e : Option.OPTION.entrySet()) {
      out.add(new Opt(e.getKey(), e.getValue()));
    }
    out.sort(Comparator.comparingInt((Opt o) -> o.entry().slot()));
    return out;
  }

  private static Map<String, Opt> optionNames() {
    Map<String, Opt> out = new LinkedHashMap<>();
    for (Opt opt : ENTRIES) {
      out.put(opt.id(), opt);
    }
    List<Opt> claimed = new ArrayList<>(ENTRIES);
    claimed.sort(Comparator.comparingInt((Opt o) -> BOUND.contains(o.id()) ? 0 : 1));
    for (Opt opt : claimed) {
      for (String was : opt.entry().active() ? opt.entry().was() : List.<String>of()) {
        Opt have = out.get(was);
        if (null == have || !have.entry().active()) {
          out.put(was, opt);
        }
      }
    }
    return out;
  }

  private static List<String> quotedNames() {
    List<String> out = new ArrayList<>();
    for (String name : NAMES) {
      if (!name.equals(BY_NAME.get(name).id()) && name.matches(".*[A-Z.].*")) {
        out.add(name);
      }
    }
    out.sort(Comparator.comparingInt((String n) -> -n.length()));
    return out;
  }

  private static Map<String, String> featureKeys() {
    Map<String, String> out = new LinkedHashMap<>();
    for (Opt opt : ENTRIES) {
      if (opt.entry().active() && null != opt.entry().feature()) {
        String key = "feature." + opt.entry().feature() + "." + opt.entry().key();
        if (!BY_NAME.containsKey(key)) {
          out.put(key, opt.id());
        }
      }
    }
    return out;
  }

  // Where this SDK sets an option a test names by its id or by a path it was
  // set at. A name no option has, beneath one that has, follows it.
  public static String pathOf(String name) {
    String head = "";
    for (String n : NAMES) {
      if ((name.equals(n) || name.startsWith(n + ".")) && n.length() > head.length()) {
        head = n;
      }
    }
    return "".equals(head) ? renamed(name, TO_PATH)
        : BY_NAME.get(head).entry().path() + name.substring(head.length());
  }

  // Where the generator sets what this SDK's model sets at a path.
  public static String homeOf(String path) {
    return renamed(path, TO_HOME);
  }

  // The options setting the first scheme's slots, by its options in slot
  // order: the credential first. A null value sets nothing.
  public static Map<String, Object> credential(Object... values) {
    return credentialAt(BOUND, values);
  }

  // The options setting a scheme's slots, as credential does.
  public static Map<String, Object> schemeCredential(Map<String, Object> scheme, Object... values) {
    return credentialAt(slotIds(scheme), values);
  }

  private static Map<String, Object> credentialAt(List<String> ids, Object[] values) {
    Map<String, Object> opts = new LinkedHashMap<>();
    for (int i = 0; i < ids.size(); i++) {
      if (i < values.length && null != values[i]) {
        place(opts, settingPath(ids.get(i)), values[i]);
      }
    }
    return opts;
  }

  // Where a test sets an option by its id: the generator's path, which atPath
  // moves to this SDK's, else the option's own path.
  public static String settingPath(String id) {
    OptionEntry entry = Option.OPTION.get(id);
    return null == entry ? id : null != entry.home() ? entry.home() : entry.path();
  }

  // Sets a value at a dotted path, merged with a map already there unless it
  // replaces it.
  public static void place(Map<String, Object> node, String path, Object value) {
    place(node, path, value, false);
  }

  public static void place(Map<String, Object> node, String path, Object value, boolean replace) {
    String[] keys = path.split("\\.", -1);
    Map<String, Object> at = node;
    for (int i = 0; i < keys.length - 1; i++) {
      if (!(at.get(keys[i]) instanceof Map)) {
        at.put(keys[i], new LinkedHashMap<String, Object>());
      }
      at = (Map<String, Object>) at.get(keys[i]);
    }
    String last = keys[keys.length - 1];
    if (replace || !(at.get(last) instanceof Map) || !(value instanceof Map)) {
      at.put(last, value);
      return;
    }
    Map<String, Object> merged = new LinkedHashMap<>((Map<String, Object>) at.get(last));
    merged.putAll((Map<String, Object>) value);
    at.put(last, merged);
  }

  private static boolean beneath(String name) {
    for (String n : NAMES) {
      if (n.startsWith(name + ".")) {
        return true;
      }
    }
    return false;
  }

  // A corpus value in a former form, given to `into` in today's; true where it
  // was one. A map holding keys no option has replaced a scalar: a number sets
  // each leaf; a string sets a list of its comma-separated parts, or a number;
  // null switches it off.
  private static boolean former(String name, Object value,
      java.util.function.BiConsumer<String, Object> into) {
    String kind = Option.kindOf(value);
    boolean replaced = !"map".equals(kind);
    if (value instanceof Map) {
      for (Object key : ((Map<?, ?>) value).keySet()) {
        String under = name + "." + key;
        if (!BY_NAME.containsKey(under) && !beneath(under)) {
          replaced = true;
        }
      }
    }
    Opt found = null;
    for (Opt opt : ENTRIES) {
      OptionEntry.Earlier earlier = opt.entry().earlier();
      if (null != earlier && (name.equals(earlier.at()) || pathOf(name).equals(earlier.at()))
          && kind.equals(earlier.from()) && replaced) {
        found = opt;
        break;
      }
    }
    if (null == found) {
      return false;
    }
    if ("option_moved".equals(found.entry().earlier().code())) {
      into.accept(found.id(), value);
    }
    else if ("null".equals(kind)) {
      into.accept(name + ".active", false);
    }
    else if (!found.id().equals(name)) {
      for (Opt opt : ENTRIES) {
        if (opt.entry().active() && opt.id().startsWith(name + ".")) {
          into.accept(opt.id(), value);
        }
      }
    }
    else {
      String text = String.valueOf(value);
      if (found.entry().dflt() instanceof List) {
        List<Object> parts = new ArrayList<>();
        for (String part : text.split(",", -1)) {
          if (!part.trim().isEmpty()) {
            parts.add(part.trim());
          }
        }
        into.accept(found.id(), parts);
      }
      else {
        Object num = null;
        try {
          double d = Double.parseDouble(text.trim());
          num = d == Math.rint(d) && !Double.isInfinite(d) ? (Object) (long) d : (Object) d;
        }
        catch (NumberFormatException e) {
          num = null;
        }
        into.accept(found.id(), null == num ? value : num);
      }
    }
    return true;
  }

  // The options a corpus case writes where this SDK sets them: by id or former
  // path, in today's form, less any it does not take, a retired one among them.
  // A feature's options in the list form of `feature` stay in its entry.
  public static Map<String, Object> translated(Map<String, Object> opts) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (null == opts) {
      return out;
    }
    Function<String, String> at = (name) -> BY_KEY.containsKey(name)
        ? pathOf(BY_KEY.get(name)) : pathOf(name);
    List<Object> feature = opts.get("feature") instanceof List ? (List<Object>) opts.get("feature") : null;
    Map<String, Object> rest = new LinkedHashMap<>(opts);
    if (null != feature) {
      rest.remove("feature");
    }
    visit(rest, "", (name, value) -> place(out, at.apply(name), value));
    if (null != feature) {
      String block = pathOf("feature") + ".";
      List<Object> entries = new ArrayList<>();
      for (Object item : feature) {
        if (!named(item)) {
          entries.add(item);
          continue;
        }
        String name = (String) ((Map<String, Object>) item).get("name");
        Map<String, Object> entry = new LinkedHashMap<>();
        entry.put("name", name);
        String own = block + name + ".";
        Map<String, Object> fopts = new LinkedHashMap<>((Map<String, Object>) item);
        fopts.remove("name");
        visit(fopts, "feature." + name, (key, value) -> {
          String path = at.apply(key);
          if (path.startsWith(own)) {
            place(entry, path.substring(own.length()), value);
          }
          else {
            place(out, path, value);
          }
        });
        entries.add(entry);
      }
      place(out, pathOf("feature"), entries, true);
    }
    return out;
  }

  private static void visit(Map<String, Object> node, String prefix,
      java.util.function.BiConsumer<String, Object> into) {
    for (String key : new TreeMap<>(node).keySet()) {
      String name = "".equals(prefix) ? key : prefix + "." + key;
      Object value = node.get(key);
      if (former(name, value, into)) {
        continue;
      }
      Opt opt = BY_NAME.get(name);
      if (value instanceof Map && !((Map<?, ?>) value).isEmpty() && beneath(name)) {
        visit((Map<String, Object>) value, name, into);
      }
      else if (null == opt || opt.entry().active()) {
        into.accept(name, value);
      }
    }
  }

  // A message naming an option by a former name, as naming it as this SDK sets it.
  public static String renamedText(String text) {
    for (String name : QUOTED) {
      StringBuilder out = new StringBuilder();
      String rest = text;
      while (true) {
        int at = rest.indexOf(name);
        if (at < 0) {
          out.append(rest);
          break;
        }
        int end = at + name.length();
        if ((0 < at && wordChar(rest.charAt(at - 1), true))
            || (end < rest.length() && wordChar(rest.charAt(end), false))) {
          out.append(rest, 0, end);
        }
        else {
          out.append(rest, 0, at).append(BY_NAME.get(name).entry().path());
        }
        rest = rest.substring(end);
      }
      text = out.toString();
    }
    return text;
  }

  // A character that continues a name: a word character or `$`, and before it a `.` too.
  private static boolean wordChar(char c, boolean before) {
    return '_' == c || '$' == c || (before && '.' == c) || (c < 128 && Character.isLetterOrDigit(c));
  }

  // The value at a dotted path.
  public static Object walk(Object node, String path) {
    return Option.walk(node, path);
  }

  // Whether a path is set, to null as well.
  private static boolean has(Object node, String path) {
    int dot = path.lastIndexOf('.');
    Object parent = dot < 0 ? node : Option.walk(node, path.substring(0, dot));
    return parent instanceof Map && ((Map<?, ?>) parent).containsKey(path.substring(dot + 1));
  }

  private static String renamed(String path, List<String[]> moves) {
    String[] move = null;
    for (String[] m : moves) {
      if ((path.equals(m[0]) || path.startsWith(m[0] + "."))
          && (null == move || move[0].length() < m[0].length())) {
        move = m;
      }
    }
    return null == move ? path : move[1] + path.substring(move[0].length());
  }

  private static final Object ABSENT = new Object();

  // Deepest first, each value leaves the maps it emptied and merges into a map
  // already at its new path.
  private static Map<String, Object> moved(Map<String, Object> opts, List<String[]> moves) {
    return moves.isEmpty() || null == opts ? opts : changed(opts, (out) -> {
      for (String[] move : moves) {
        Object val = take(out, move[0].split("\\.", -1));
        if (ABSENT != val) {
          put(out, move[1].split("\\.", -1), val);
        }
      }
    });
  }

  private static final List<String> RETIRED = ENTRIES.stream()
      .filter((opt) -> null != opt.entry().retired()).map((opt) -> opt.entry().path()).toList();

  // Options less each retired one they only clear, which this SDK refuses in any form.
  private static Map<String, Object> cleared(Map<String, Object> opts) {
    return RETIRED.isEmpty() || null == opts ? opts : changed(opts, (out) -> {
      for (String path : RETIRED) {
        Object val = walk(out, path);
        if (Boolean.FALSE.equals(val) || "".equals(val)) {
          take(out, path.split("\\.", -1));
        }
      }
    });
  }

  // The options the model requires, each with the value a test that leaves it out gives.
  private static final List<Opt> ASKED =
      ENTRIES.stream().filter((opt) -> null != opt.entry().example()).toList();

  // Options at their paths, with the example of each required one a live client
  // lacks but those at `left`: a feature's only where they, or the model, turn
  // the feature on, and for the scheme the set their own credential chooses.
  public static Map<String, Object> filled(Map<String, Object> opts, String... left) {
    return ASKED.isEmpty() ? opts : changed(null == opts ? Map.of() : opts, (out) -> {
      if (Boolean.TRUE.equals(walk(out, pathOf("test.active")))
          || Boolean.TRUE.equals(walk(out, pathOf("feature.test.active")))) {
        return;
      }
      for (Opt opt : ASKED) {
        OptionEntry entry = opt.entry();
        if (!Arrays.asList(left).contains(entry.path()) && vacant(out, entry.path())
            && (null == entry.feature() || turnedOn(out, entry.feature()))) {
          Map<String, Object> set = "auth.scheme".equals(opt.id()) ? setOf(out) : null;
          Object name = null == set ? "" : set.get("name");
          put(out, entry.path().split("\\.", -1), copy("".equals(name) ? entry.example() : name));
        }
      }
    });
  }

  // Whether a value put at a path would replace none.
  private static boolean vacant(Object node, String path) {
    for (String key : path.split("\\.", -1)) {
      if (!(node instanceof Map<?, ?> held)) {
        return false;
      }
      if (!held.containsKey(key)) {
        return true;
      }
      node = held.get(key);
    }
    return false;
  }

  // The options of a client that sets none, read once.
  private static final class Started {
    static final Map<String, Object> OPTIONS = ProjectNameSDK.testSDK().options();
  }

  public static boolean turnedOn(Map<String, Object> opts, String name) {
    String path = pathOf("feature." + name + ".active");
    Object given = walk(opts, path);
    return Boolean.TRUE.equals(null == given ? walk(Started.OPTIONS, path) : given);
  }

  // A copy of options, changed while a feature list is the map it names.
  private static Map<String, Object> changed(Map<String, Object> opts, Consumer<Map<String, Object>> change) {
    Map<String, Object> out = (Map<String, Object>) copy(opts);
    List<Object> list = out.get("feature") instanceof List ? (List<Object>) out.get("feature") : null;
    if (null != list) {
      Map<String, Object> fmap = new LinkedHashMap<>();
      for (Object item : list) {
        if (named(item)) {
          Map<String, Object> rest = (Map<String, Object>) copy(item);
          rest.remove("name");
          fmap.put((String) ((Map<String, Object>) item).get("name"), rest);
        }
      }
      out.put("feature", fmap);
    }
    change.accept(out);
    if (null != list) {
      Map<String, Object> fmap = out.get("feature") instanceof Map
          ? (Map<String, Object>) out.get("feature") : new LinkedHashMap<>();
      List<Object> rebuilt = new ArrayList<>();
      List<String> listed = new ArrayList<>();
      for (Object item : list) {
        if (named(item)) {
          String name = (String) ((Map<String, Object>) item).get("name");
          listed.add(name);
          rebuilt.add(entry(name, fmap.get(name)));
        }
        else {
          rebuilt.add(item);
        }
      }
      for (Map.Entry<String, Object> e : fmap.entrySet()) {
        if (!listed.contains(e.getKey())) {
          rebuilt.add(entry(e.getKey(), e.getValue()));
        }
      }
      out.put("feature", rebuilt);
    }
    return out;
  }

  private static boolean named(Object item) {
    return item instanceof Map && ((Map<String, Object>) item).get("name") instanceof String;
  }

  private static Map<String, Object> entry(String name, Object rest) {
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("name", name);
    if (rest instanceof Map) {
      out.putAll((Map<String, Object>) rest);
    }
    return out;
  }

  private static Object copy(Object val) {
    if (!(val instanceof Map)) {
      return val;
    }
    Map<String, Object> out = new LinkedHashMap<>();
    for (Map.Entry<String, Object> e : ((Map<String, Object>) val).entrySet()) {
      out.put(e.getKey(), copy(e.getValue()));
    }
    return out;
  }

  private static Object take(Map<String, Object> node, String[] keys) {
    List<Map<String, Object>> chain = new ArrayList<>();
    chain.add(node);
    Map<String, Object> at = node;
    for (int i = 0; i < keys.length - 1; i++) {
      if (!(at.get(keys[i]) instanceof Map)) {
        return ABSENT;
      }
      at = (Map<String, Object>) at.get(keys[i]);
      chain.add(at);
    }
    String last = keys[keys.length - 1];
    if (!at.containsKey(last)) {
      return ABSENT;
    }
    Object val = at.remove(last);
    for (int i = chain.size() - 1; 0 < i && chain.get(i).isEmpty(); i--) {
      chain.get(i - 1).remove(keys[i - 1]);
    }
    return val;
  }

  private static void put(Map<String, Object> node, String[] keys, Object val) {
    Map<String, Object> at = node;
    for (int i = 0; i < keys.length - 1; i++) {
      if (!(at.get(keys[i]) instanceof Map)) {
        at.put(keys[i], new LinkedHashMap<String, Object>());
      }
      at = (Map<String, Object>) at.get(keys[i]);
    }
    String last = keys[keys.length - 1];
    if (at.get(last) instanceof Map && val instanceof Map) {
      Map<String, Object> merged = new LinkedHashMap<>((Map<String, Object>) val);
      merged.putAll((Map<String, Object>) at.get(last));
      at.put(last, merged);
    }
    else {
      at.put(last, val);
    }
  }

  // A client with features of a test's own, given as extend. Where this SDK
  // retires that option, each active one joins the client after construction,
  // at the end of its features, as the constructor would have added it.
  public static ProjectNameSDK extendedClient(Map<String, Object> opts) {
    return extendedClient(opts, ProjectNameSDK::new);
  }

  public static ProjectNameSDK extendedClient(Map<String, Object> opts,
      Function<Map<String, Object>, ProjectNameSDK> build) {
    Map<String, Object> placed = atPath(opts);
    OptionEntry extend = Option.OPTION.get("extend");
    if (null == extend || null == extend.retired() || null == placed
        || !(placed.get("extend") instanceof List)) {
      return build.apply(placed);
    }
    Map<String, Object> rest = new LinkedHashMap<>(placed);
    List<Object> features = (List<Object>) rest.remove("extend");
    ProjectNameSDK client = build.apply(rest);
    Context root = client.getRootCtx();
    Utility utility = client.getUtility();
    for (Object item : features) {
      if (!(item instanceof Feature)) {
        continue;
      }
      Feature f = (Feature) item;
      Object active = Option.featureOption(root, f.getName(), "active");
      if (active instanceof Boolean ? (Boolean) active : f.getActive()) {
        utility.featureAdd.apply(root, f);
        // A java feature does nothing until initialised, as the constructor does.
        utility.featureInit.apply(root, f);
      }
    }
    return client;
  }

  private static List<Map<String, Object>> schemes() {
    return configList("schemes");
  }

  // The sets of schemes this SDK's config declares.
  public static List<Map<String, Object>> sets() {
    return configList("sets");
  }

  private static List<Map<String, Object>> configList(String key) {
    return maps(Config.sharedConfig().get(key));
  }

  private static List<Map<String, Object>> maps(Object list) {
    List<Map<String, Object>> out = new ArrayList<>();
    for (Object s : list instanceof List ? (List<?>) list : List.of()) {
      Map<String, Object> item = Helpers.toMapAny(s);
      if (null != item) {
        out.add(item);
      }
    }
    return out;
  }

  private static Map<String, Object> schemeAt(int i) {
    List<Map<String, Object>> all = schemes();
    return i < all.size() ? all.get(i) : null;
  }

  // The set a client of these options (at their paths) uses. A set is chosen
  // by the values its schemes' slots hold too.
  public static Map<String, Object> setOf(Map<String, Object> opts) {
    List<String> ids = new ArrayList<>(List.of("auth.active", "auth.scheme", "server.name", "base"));
    for (Map<String, Object> set : sets()) {
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        Map<String, Object> slot = Helpers.toMapAny(scheme.get("slot"));
        for (Object id : null == slot ? List.of() : slot.values()) {
          if (id instanceof String text && !ids.contains(text)) {
            ids.add(text);
          }
        }
      }
    }
    Map<String, Object> scope = new LinkedHashMap<>();
    for (String id : ids) {
      if (null != opts && has(opts, pathOf(id))) {
        place(scope, pathOf(id), Option.walk(opts, pathOf(id)));
      }
    }
    Object name = Option.walk(ProjectNameSDK.testSDK(null, scope).options(), pathOf("auth.scheme"));
    for (Map<String, Object> set : sets()) {
      if (name instanceof String && name.equals(set.get("name"))) {
        return set;
      }
    }
    return null;
  }

  // The scheme a client of these options uses, where its set holds one.
  public static Map<String, Object> schemeOf(Map<String, Object> opts) {
    List<Map<String, Object>> inset = Option.setSchemes(setOf(opts));
    if (1 == inset.size()) {
      for (Map<String, Object> scheme : schemes()) {
        if (Objects.equals(inset.get(0).get("name"), scheme.get("name"))) {
          return scheme;
        }
      }
    }
    return null;
  }

  // Whether a client of these options would sign.
  public static boolean signs(Map<String, Object> opts) {
    for (Map<String, Object> scheme : Option.setSchemes(setOf(opts))) {
      if ("hmac".equals(scheme.get("kind"))) {
        return true;
      }
    }
    return false;
  }

  // The kinds of scheme that place a credential, and those that send it as given.
  public static final List<String> PLACING = List.of("apikey", "bearer", "basic");
  public static final List<String> RAW = List.of("apikey", "bearer");

  // A scheme's options by slot, the credential's slot first.
  public static List<String> slotIds(Map<String, Object> scheme) {
    Map<String, Object> slot = null == scheme ? null : Helpers.toMapAny(scheme.get("slot"));
    List<String> names = new ArrayList<>(null == slot ? List.of() : new TreeMap<>(slot).keySet());
    names.sort(Comparator.comparingInt((String n) -> SLOTS.contains(n) ? SLOTS.indexOf(n) : SLOTS.size()));
    List<String> ids = new ArrayList<>();
    for (String name : names) {
      if (slot.get(name) instanceof String id) {
        ids.add(id);
      }
    }
    return ids;
  }

  // A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
  public static List<String> setIds(Map<String, Object> set) {
    List<String> ids = new ArrayList<>();
    for (Map<String, Object> scheme : Option.setSchemes(set)) {
      List<String> each = "client".equals(scheme.get("kind")) || "refresh".equals(scheme.get("kind"))
          ? java.util.Collections.singletonList(Option.slotId(scheme, "token")) : slotIds(scheme);
      for (String id : each) {
        if (null != id && !id.isEmpty() && !ids.contains(id)) {
          ids.add(id);
        }
      }
    }
    return ids;
  }

  // Pins options to a scheme of one of `kinds` (by default, one that places a
  // credential), sent alone, as a test of where the credential goes needs:
  // options whose client would use another set, or whose values sit in another
  // scheme of such a kind than the one their client uses, are pinned to the
  // first such scheme placing it where the primary does, each value moved slot
  // by slot. Null where the API declares none.
  public static Map<String, Object> keyed(Map<String, Object> opts) {
    return keyed(opts, PLACING);
  }

  public static Map<String, Object> keyed(Map<String, Object> opts, List<String> kinds) {
    Map<String, Object> given = null == opts ? new LinkedHashMap<>() : opts;
    Map<String, Object> set = setOf(given);
    if (null == set) {
      return given;
    }
    Map<String, Object> chosen = schemeOf(given);
    List<String> own = null != chosen ? slotIds(chosen) : setIds(set);
    // Where the client's own scheme holds no value, the values are those of
    // the first scheme of such a kind that holds one.
    Map<String, Object> holder = null;
    if (!holds(given, own)) {
      for (Map<String, Object> each : sets()) {
        for (Map<String, Object> scheme : Option.setSchemes(each)) {
          if (null == holder && kinds.contains(scheme.get("kind")) && holds(given, slotIds(scheme))) {
            holder = scheme;
          }
        }
      }
    }
    if (null != chosen && kinds.contains(chosen.get("kind")) && null == holder) {
      return given;
    }
    List<Object> alone = new ArrayList<>();
    for (Map<String, Object> each : sets()) {
      List<Map<String, Object>> inset = Option.setSchemes(each);
      if (1 == inset.size()) {
        alone.add(inset.get(0).get("name"));
      }
    }
    Object primary = placement(schemeAt(0));
    for (Map<String, Object> scheme : schemes()) {
      if (!alone.contains(scheme.get("name")) || !kinds.contains(scheme.get("kind"))
          || !primary.equals(placement(scheme))) {
        continue;
      }
      Map<String, Object> out = (Map<String, Object>) copy(given);
      List<String> to = slotIds(scheme);
      List<Object> values = new ArrayList<>();
      for (String id : null != holder ? slotIds(holder) : own) {
        Object val = take(out, Option.OPTION.get(id).path().split("\\.", -1));
        values.add(ABSENT == val ? null : val);
      }
      place(out, pathOf("auth.scheme"), scheme.get("name"));
      for (int i = 0; i < values.size() && i < to.size(); i++) {
        if (null != values.get(i)) {
          place(out, Option.OPTION.get(to.get(i)).path(), values.get(i));
        }
      }
      return out;
    }
    return null;
  }

  // Whether any of these options holds a value.
  private static boolean holds(Map<String, Object> opts, List<String> ids) {
    for (String id : ids) {
      OptionEntry entry = Option.OPTION.get(id);
      if (null != entry && null != Option.walk(opts, entry.path())) {
        return true;
      }
    }
    return false;
  }

  private static Object placement(Map<String, Object> scheme) {
    Map<String, Object> auth = null == scheme ? null : Helpers.toMapAny(scheme.get("auth"));
    Object in = null == auth ? null : auth.get("in");
    return in instanceof String && !"".equals(in) ? in : "header";
  }

  // Why a test of where the credential goes skips: no scheme places one alone where
  // the client signs or sends several, or each encodes the key a raw case sends as given.
  public static final String UNKEYED = "a client of these options signs or sends several credentials, and this SDK declares"
      + " no scheme placing one alone where its primary does";
  public static final String UNRAW = "this SDK declares no scheme sending a key as given where"
      + " its primary places one";

  // A client that would sign is refused while the signer is off, so where
  // this SDK carries the signer these options switch it on, as a caller would.
  public static Map<String, Object> signed(Map<String, Object> opts) {
    Map<String, Object> given = null == opts ? new LinkedHashMap<>() : opts;
    Map<String, Object> carried = Helpers.toMapAny(Config.sharedConfig().get("feature"));
    if (null == carried || null == carried.get("hmac") || !signs(given)) {
      return given;
    }
    Map<String, Object> out = (Map<String, Object>) copy(given);
    place(out, "feature.hmac.active", true);
    return out;
  }

  private record Endpoint(String entity, String op, Map<String, Object> point) {}

  // Every endpoint of these operations, entity by entity.
  private static List<Endpoint> endpoints(String... opnames) {
    Map<String, Object> entities = Helpers.toMapAny(Config.sharedConfig().get("entity"));
    List<Endpoint> out = new ArrayList<>();
    for (Map.Entry<String, Object> entity : new TreeMap<>(null == entities ? Map.of() : entities).entrySet()) {
      for (String op : opnames) {
        for (Map<String, Object> point : maps(walk(entity.getValue(), "op." + op + ".points"))) {
          out.add(new Endpoint(entity.getKey(), op, point));
        }
      }
    }
    return out;
  }

  // What this SDK can be asked: its lists and loads, or its writes where it
  // declares neither.
  private static List<Endpoint> askable() {
    List<Endpoint> reads = endpoints("list", "load");
    return reads.isEmpty() ? endpoints("remove", "update", "patch", "create") : reads;
  }

  // Why a test that calls an operation skips.
  public static final String UNCALLED = "this SDK declares no operation to call";

  // What a call has to give an endpoint: each argument it requires, by its
  // type, any other name that chooses the endpoint but one the client sends,
  // and its action.
  public static Map<String, Object> neededArgs(Map<String, Object> point) {
    List<Map<String, Object>> routed = new ArrayList<>();
    for (String kind : List.of("query", "header", "cookie")) {
      routed.addAll(maps(walk(point, "args." + kind)));
    }
    Map<String, Object> out = new LinkedHashMap<>();
    for (Object name : walk(point, "select.exist") instanceof List<?> names ? names : List.of()) {
      if (routed.stream().noneMatch((arg) -> name.equals(arg.get("name")))) {
        out.put((String) name, "x01");
      }
    }
    List<Map<String, Object>> args = maps(walk(point, "args.params"));
    args.addAll(routed);
    for (Map<String, Object> arg : args) {
      if (Boolean.TRUE.equals(arg.get("reqd"))) {
        out.put((String) arg.get("name"), sample(arg.get("type")));
      }
    }
    Object action = walk(point, "select.$action");
    if (null != action) {
      out.put("$action", action);
    }
    return out;
  }

  private static Object sample(Object type) {
    return switch (String.valueOf(type).replaceAll("[^A-Z]", "")) {
      case "INTEGER", "NUMBER" -> 1;
      case "BOOLEAN" -> true;
      default -> "x01";
    };
  }

  // The calls of a client that can reach the API, each to be run with what its
  // endpoint needs. An operation the config declares and no accessor answers
  // is an error.
  public static List<Runnable> calls(ProjectNameSDK client) {
    Map<String, Method> found = new TreeMap<>();
    for (Method accessor : client.getClass().getMethods()) {
      if (1 == accessor.getParameterCount() && Map.class.isAssignableFrom(accessor.getParameterTypes()[0])
          && SdkEntity.class.isAssignableFrom(accessor.getReturnType())) {
        found.put(open(client, accessor).getName(), accessor);
      }
    }
    List<Runnable> out = new ArrayList<>();
    for (Endpoint one : askable()) {
      Method accessor = found.get(one.entity());
      if (null == accessor) {
        throw new IllegalStateException(
            "no accessor of this client answers " + one.entity() + "." + one.op());
      }
      out.add(() -> run(open(client, accessor), one.op(), neededArgs(one.point())));
    }
    return out;
  }

  private static SdkEntity open(ProjectNameSDK client, Method accessor) {
    try {
      return (SdkEntity) accessor.invoke(client, (Object) null);
    }
    catch (ReflectiveOperationException e) {
      throw new IllegalStateException(e);
    }
  }

  private static Object run(SdkEntity ent, String op, Map<String, Object> args) {
    return switch (op) {
      case "list" -> ent.list(args, null);
      case "load" -> ent.load(args, null);
      case "remove" -> ent.remove(args, null);
      case "update" -> ent.update(args, null);
      case "patch" -> ent.patch(args, null);
      default -> ent.create(args, null);
    };
  }
}
