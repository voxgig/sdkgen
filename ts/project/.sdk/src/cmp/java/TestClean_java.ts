import {
  cmp,
  File,
  Content,
  cleanSkips,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props
  const javapackage: string = props.javapackage

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  File({ name: 'CleanTest.' + target.ext }, () => {
    Content(render(javapackage, model.const.Name + 'SDK', auth, cleanSkips(model)))
  })
})


function render(jp: string, sdk: string, auth: {
  suppressed: boolean, where: string, name: string, basic: boolean
}, skips: { body: string, raw: string[], answer: string }): string {
  return `package ${jp}.sdktest;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.net.Authenticator;
import java.net.CookieHandler;
import java.net.ProxySelector;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpHeaders;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.HexFormat;
import java.util.IdentityHashMap;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.NoSuchElementException;
import java.util.Optional;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.Executor;
import java.util.concurrent.Flow;
import java.util.function.BiFunction;
import java.util.function.BiPredicate;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;
import java.util.logging.Handler;
import java.util.logging.Level;
import java.util.logging.LogRecord;
import java.util.logging.Logger;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLParameters;
import javax.net.ssl.SSLSession;

import org.junit.jupiter.api.Test;

import ${jp}.core.Config;
import ${jp}.core.Context;
import ${jp}.core.Entity;
import ${jp}.core.Helpers;
import ${jp}.core.OptionEntry;
import ${jp}.core.${sdk};
import ${jp}.core.SdkEntity;
import ${jp}.core.SdkError;
import ${jp}.core.Utility;
import ${jp}.feature.BaseFeature;
import ${jp}.utility.Json;
import ${jp}.utility.Option;
import ${jp}.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
public class CleanTest {

  // Generated: the credential's wire placement is fixed when the SDK is built.
  static final boolean AUTH_SUPPRESSED = ${auth.suppressed};
  static final String AUTH_WHERE = ${JSON.stringify(auth.where)};
  static final String AUTH_NAME = ${JSON.stringify(auth.name)};
  static final boolean AUTH_BASIC = ${auth.basic};

  static final String CANARY_CREDENTIAL = "CANARY-APIKEY-k9x2m7q4p1";
  static final String CANARY_SECRET = "CANARY-SECRET-w3e8r5t2y6";
  static final String CANARY_HEADER = "CANARY-HEADER-z1x4c7v0b3";
  static final String CANARY_VALUE = "CANARY-VALUE-n5m8b2v9c4";

  // The options the client's set binds, its credential's first.
  static final List<String> KEYS = RunnerSupport.setIds(RunnerSupport.setOf(null));

  // The values a sweep's client registers. Where the client takes no
  // credential, nothing else registers the credential canary the scenarios quote.
  static final List<Object> VALUES = KEYS.isEmpty()
      ? List.of(CANARY_VALUE, CANARY_CREDENTIAL) : List.of(CANARY_VALUE);

  static final String MASK = "[redacted]";

  // A set of signing schemes places no credential in the request: its
  // signature is written on the transport's own copy, which no diagnostic reads.
  static final boolean SIGNS = signsAlone();

  static final String NO_OP =
      "no operation of this SDK completes against a plain 200; nothing to sweep";

  // Generated: why no body of bytes is swept, "" where a write sends one, and
  // why no answer is.
  static final String NO_BODY = ${JSON.stringify(skips.body)};
  static final String NO_ANSWER = ${JSON.stringify(skips.answer)};

  // Generated: the operations that answer a plain call with text or bytes.
  static final List<String> RAW_ANSWERS = List.of(${skips.raw.map((name) => JSON.stringify(name)).join(', ')});

  static final String NO_LINK =
      "no answer of this SDK hands out a link to a file; nothing to sweep";

  // The logger the log feature builds when handed none.
  static final String LOGGER_NAME = "${sdk}.log";

  // Every form a canary can travel in.
  static final List<String> FORMS = new ArrayList<>();

  // Every other credential record holds a canary of its own, which the client
  // registers by the record's secret flag, wherever the model moves it.
  static final List<String[]> RECORDS = records();

  static {
    for (String v : List.of(CANARY_CREDENTIAL, CANARY_SECRET, CANARY_HEADER, CANARY_VALUE)) {
      FORMS.add(v);
      FORMS.add(base64(v));
      FORMS.add(URLEncoder.encode(v, StandardCharsets.UTF_8));
    }
    FORMS.add(base64(CANARY_CREDENTIAL + ":" + CANARY_SECRET));
    for (String[] record : RECORDS) {
      FORMS.add(record[1]);
      FORMS.add(base64(record[1]));
      FORMS.add(URLEncoder.encode(record[1], StandardCharsets.UTF_8));
    }
  }

  static List<String[]> records() {
    Map<String, Object> filled = RunnerSupport.credential(CANARY_CREDENTIAL, CANARY_SECRET);
    List<String> ids = new ArrayList<>();
    for (Map.Entry<String, OptionEntry> e : Option.OPTION.entrySet()) {
      if (e.getValue().active() && e.getValue().secret()
          && null == RunnerSupport.walk(filled, RunnerSupport.settingPath(e.getKey()))) {
        ids.add(e.getKey());
      }
    }
    java.util.Collections.sort(ids);
    List<String[]> out = new ArrayList<>();
    for (int i = 0; i < ids.size(); i++) {
      out.add(new String[] {ids.get(i),
          "CANARY-RECORD" + i + "-" + ids.get(i).replaceAll("[^A-Za-z0-9]", "") + "-q7w3e1"});
    }
    return out;
  }

  static boolean signsAlone() {
    ${sdk} sdk = construct(RunnerSupport.credential(CANARY_CREDENTIAL, CANARY_SECRET));
    Object name = RunnerSupport.walk(RunnerSupport.atHome(sdk.options()), "auth.scheme");
    Object sets = sdk.getRootCtx().config.get("sets");
    for (Object each : sets instanceof List ? (List<?>) sets : List.of()) {
      Map<String, Object> set = Helpers.toMapAny(each);
      if (null != set && null != name && name.equals(set.get("name"))) {
        for (Map<String, Object> scheme : Option.setSchemes(set)) {
          if (!"hmac".equals(scheme.get("kind"))) {
            return false;
          }
        }
        return true;
      }
    }
    return false;
  }

  static String base64(String s) {
    return Base64.getEncoder().encodeToString(s.getBytes(StandardCharsets.UTF_8));
  }

  // The marker a body of bytes carries.
  static final String CONTENT = "CANARY-CONTENT-b7n3v9x1c5";
  static final byte[] CONTENT_BYTES = CONTENT.getBytes(StandardCharsets.UTF_8);

  // The marker a response of bytes carries, as the default transport hands
  // on a body it read into text.
  static final String RESPONSE = "CANARY-RESPONSE-k2m8q4w6z0";

  // A secret that the SDK is never told of, which only its field's name gives away.
  static final String FIELD = "CANARY-FIELD-h4g7j2k9l1";

  // Every value this SDK accepts as a raw body.
  static final Map<String, Supplier<Object>> CARRIERS = new LinkedHashMap<>();

  static {
    CARRIERS.put("byte[]", () -> CONTENT_BYTES.clone());
    CARRIERS.put("InputStream", () -> new ByteArrayInputStream(CONTENT_BYTES));
    CARRIERS.put("String", () -> CONTENT);
  }

  static final class Sink {
    final String name;
    final String text;

    Sink(String name, String text) {
      this.name = name;
      this.text = text;
    }
  }

  static Map<String, Object> jm(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < kv.length - 1; i += 2) {
      out.put(String.valueOf(kv[i]), kv[i + 1]);
    }
    return out;
  }

  // Header maps keep the caller's spelling; the assertion should not care.
  static Object header(Object map, String name) {
    Map<String, Object> m = Helpers.toMapAny(map);
    if (m == null) {
      return null;
    }
    for (Map.Entry<String, Object> e : m.entrySet()) {
      if (e.getKey().equalsIgnoreCase(name)) {
        return e.getValue();
      }
    }
    return null;
  }

  static List<String> leaks(String text) {
    List<String> out = new ArrayList<>();
    for (String f : FORMS) {
      if (text.contains(f)) {
        out.add(f);
      }
    }
    return out;
  }

  // The values of a byte array as a list prints them, unspaced.
  static String byteValues(byte[] bytes) {
    String listed = Arrays.toString(bytes).replace(" ", "");
    return listed.substring(1, listed.length() - 1);
  }

  static List<String> contentLeaks(String text) {
    return contentLeaks(text, CONTENT);
  }

  // The forms bytes travel in once copied: text, a list of byte values, hex,
  // base64 with or without its padding.
  static List<String> contentLeaks(String text, String marker) {
    byte[] bytes = marker.getBytes(StandardCharsets.UTF_8);
    String flat = text.replaceAll("\\\\s+", "");
    List<String> found = new ArrayList<>();
    if (text.contains(marker)) {
      found.add("text");
    }
    if (flat.contains(byteValues(bytes))) {
      found.add("byte values");
    }
    if (flat.toLowerCase(Locale.ROOT).contains(HexFormat.of().formatHex(bytes))) {
      found.add("hex");
    }
    if (flat.contains(base64(marker).replace("=", ""))) {
      found.add("base64");
    }
    return found;
  }

  static boolean isFunction(Object v) {
    return v instanceof Function || v instanceof Supplier || v instanceof Consumer
        || v instanceof BiFunction || v instanceof Runnable || v instanceof Utility.CtxFn
        || v instanceof Utility.FetcherFn || v.getClass().isSynthetic();
  }

  // The SDK's JSON emitter prints only maps, lists and scalars, so the
  // sweep reads every other object the way a reflective serialiser would:
  // its public fields, plus its own toString. This is what lets the negative
  // control see the raw spec: with clean off the error carries the live Spec.
  // A context is read as its serialised record, which is what it prints.
  static Object plain(Object v, int depth, IdentityHashMap<Object, Boolean> seen) {
    if (v == null || v instanceof String || v instanceof Number || v instanceof Boolean
        || v instanceof Character || v instanceof Enum) {
      return v;
    }
    if (isFunction(v)) {
      return null;
    }
    if (32 <= depth || seen.containsKey(v)) {
      return "[circular]";
    }
    seen.put(v, Boolean.TRUE);
    try {
      if (v instanceof Map) {
        Map<String, Object> out = new LinkedHashMap<>();
        for (Map.Entry<?, ?> e : ((Map<?, ?>) v).entrySet()) {
          out.put(String.valueOf(e.getKey()), plain(e.getValue(), depth + 1, seen));
        }
        return out;
      }
      if (v instanceof List) {
        List<Object> out = new ArrayList<>();
        for (Object e : (List<Object>) v) {
          out.add(plain(e, depth + 1, seen));
        }
        return out;
      }
      // Bytes print as their values, which is how such a serialiser shows them.
      if (v instanceof byte[]) {
        List<Object> out = new ArrayList<>();
        for (byte b : (byte[]) v) {
          out.add((int) b);
        }
        return out;
      }
      if (v instanceof Context) {
        return plain(((Context) v).toMap(), depth + 1, seen);
      }
      Map<String, Object> out = new LinkedHashMap<>();
      out.put("$string", String.valueOf(v));
      if (v instanceof Throwable) {
        out.put("$message", String.valueOf(((Throwable) v).getMessage()));
      }
      for (Field f : v.getClass().getFields()) {
        if (Modifier.isStatic(f.getModifiers())) {
          continue;
        }
        try {
          out.put(f.getName(), plain(f.get(v), depth + 1, seen));
        }
        catch (ReflectiveOperationException | RuntimeException e) {
          // unreadable field: nothing to sweep
        }
      }
      return out;
    }
    finally {
      seen.remove(v);
    }
  }

  static String stack(Throwable err) {
    StringWriter sw = new StringWriter();
    err.printStackTrace(new PrintWriter(sw));
    return sw.toString();
  }

  interface Text {
    String get();
  }

  static void push(List<Sink> out, String name, Text fn) {
    try {
      out.add(new Sink(name, fn.get()));
    }
    catch (RuntimeException e) {
      // a print that throws leaks nothing
    }
  }

  // Every print of a value: the SDK's JSON, its stringify, the object's own
  // toString; for an error also the message and the stack trace.
  static void forms(List<Sink> out, String name, Object val) {
    push(out, name + ":json", () -> Struct.jsonify(plain(val, 0, new IdentityHashMap<>())));
    push(out, name + ":stringify", () -> Struct.stringify(plain(val, 0, new IdentityHashMap<>())));
    push(out, name + ":string", () -> String.valueOf(val));
    if (val instanceof Throwable) {
      push(out, name + ":message", () -> String.valueOf(((Throwable) val).getMessage()));
      push(out, name + ":stack", () -> stack((Throwable) val));
    }
    if (val instanceof SdkError) {
      push(out, name + ":map", () -> Struct.jsonify(((SdkError) val).toMap()));
    }
    if (val instanceof Context) {
      push(out, name + ":map", () -> Struct.jsonify(((Context) val).toMap()));
    }
  }

  // A sink that is BOTH a Function and a Consumer: the option spec types a
  // callback as a function, which the struct validator recognises only as
  // Function or Supplier, while the feature reads its sink as a Consumer.
  static final class Capture implements Consumer<Map<String, Object>>, Function<Object, Object> {
    final List<Sink> sinks;
    final String name;

    Capture(List<Sink> sinks, String name) {
      this.sinks = sinks;
      this.name = name;
    }

    @Override
    public void accept(Map<String, Object> rec) {
      forms(this.sinks, this.name, rec);
    }

    @Override
    public Object apply(Object rec) {
      forms(this.sinks, this.name, rec);
      return null;
    }
  }

  // A sink keeping each record it is handed, under name.
  static Capture capture(List<Sink> sinks, String name) {
    return new Capture(sinks, name);
  }

  // Captures the serialised context from inside the pipeline: what a hook
  // author would hand to a logger. Public, as hook dispatch is reflective
  // and skips a method it cannot access.
  public static final class CaptureFeature extends BaseFeature {
    final List<Sink> sinks;

    CaptureFeature(List<Sink> sinks) {
      super("capture", "0.0.1", true);
      this.sinks = sinks;
    }

    @Override
    public void preRequest(Context ctx) {
      forms(this.sinks, "ctx@PreRequest", ctx);
    }

    @Override
    public void preResponse(Context ctx) {
      forms(this.sinks, "ctx@PreResponse", ctx);
    }

    @Override
    public void preUnexpected(Context ctx) {
      forms(this.sinks, "ctx@PreUnexpected", ctx);
    }
  }

  // A feature that fails from inside the pipeline, quoting the request it
  // saw in the code and the message. makeError cleans a failed stage, but
  // PreUnexpected fires inside makeError: what a hook throws there does not
  // pass through it.
  public static final class ThrowFeature extends BaseFeature {
    final boolean unexpected;

    ThrowFeature(boolean unexpected) {
      super("throwhook", "0.0.1", true);
      this.unexpected = unexpected;
    }

    static RuntimeException saw(Context ctx) {
      String saw = "hook saw " + Struct.jsonify(plain(ctx.spec, 0, new IdentityHashMap<>()));
      return ctx.makeError(saw, saw);
    }

    @Override
    public void preResponse(Context ctx) {
      throw saw(ctx);
    }

    @Override
    public void preUnexpected(Context ctx) {
      if (this.unexpected) {
        throw saw(ctx);
      }
    }
  }

  // A stream that fails while the caller iterates it, quoting a credential.
  public static final class StreamThrowFeature extends BaseFeature {
    StreamThrowFeature() {
      super("streamthrow", "0.0.1", true);
    }

    @Override
    public void preDone(Context ctx) {
      ctx.result.stream = () -> new Iterator<Object>() {
        @Override
        public boolean hasNext() {
          throw new RuntimeException("stream saw " + CANARY_CREDENTIAL);
        }

        @Override
        public Object next() {
          throw new NoSuchElementException();
        }
      };
    }
  }

  // A stream that succeeds, yielding the result's items.
  public static final class StreamOkFeature extends BaseFeature {
    StreamOkFeature() {
      super("streamok", "0.0.1", true);
    }

    @Override
    public void preDone(Context ctx) {
      List<Object> items = new ArrayList<>();
      if (ctx.result.resdata instanceof List) {
        items.addAll((List<Object>) ctx.result.resdata);
      }
      else if (ctx.result.resdata != null) {
        items.add(ctx.result.resdata);
      }
      ctx.result.stream = items::iterator;
    }
  }

  static boolean hasFeature(String name) {
    Map<String, Object> fm = Helpers.toMapAny(Config.sharedConfig().get("feature"));
    return fm != null && fm.get(name) != null;
  }

  static Map<String, Object> response(int status, Object data, Map<String, Object> headers) {
    Map<String, Object> h = new LinkedHashMap<>();
    h.put("content-type", "application/json");
    if (headers != null) {
      h.putAll(headers);
    }
    final Object body = data;
    return jm(
        "status", status,
        "statusText", status < 400 ? "OK" : "ERR",
        "headers", h,
        "json", (Supplier<Object>) () -> body,
        "body", Struct.jsonify(body));
  }

  static final class Scenario {
    final String name;
    final Utility.FetcherFn respond;

    Scenario(String name, Utility.FetcherFn respond) {
      this.name = name;
      this.respond = respond;
    }
  }

  // A response under the type it declares, as the default transport hands one
  // on: read into text, and marked where that did not parse.
  static Scenario textScenario(String name, int status, String type, String text) {
    Object parsed = Json.parseOrNull(text);
    return new Scenario(name, (ctx, url, fetchdef) -> jm(
        "status", status,
        "statusText", status < 400 ? "OK" : "ERR",
        "headers", jm("content-type", type),
        "json", (Supplier<Object>) () -> parsed,
        "body", text,
        "unreadable", parsed == null));
  }

  static Scenario bytesScenario(int status, String type) {
    return textScenario("bytes", status, type, RESPONSE);
  }

  static final List<Scenario> SCENARIOS = List.of(
      new Scenario("ok", (ctx, url, fetchdef) ->
          response(200, jm("id", "i1", "name", "n1"), jm("x-session-token", "RESP-TOKEN-a1b2c3d4e5"))),
      new Scenario("notfound", (ctx, url, fetchdef) ->
          response(404, jm("error", "no such record"), null)),
      new Scenario("server", (ctx, url, fetchdef) ->
          response(500, jm("error", "boom"), null)),
      new Scenario("transport", (ctx, url, fetchdef) -> {
        throw new RuntimeException("socket hang up (URL was: \\"" + url + "\\")");
      }),
      new Scenario("notjson", (ctx, url, fetchdef) -> jm(
          "status", 200,
          "statusText", "OK",
          "headers", new LinkedHashMap<String, Object>(),
          "json", (Supplier<Object>) () -> {
            throw new RuntimeException("Unexpected token < in JSON");
          },
          "body", "<html>")));

  // Offline, as every generated suite is: test mode resolves a required
  // server variable to test-<name>, and with the test feature off the
  // scenario's own transport answers.
  static Map<String, Object> offline(Map<String, Object> opts) {
    Map<String, Object> out = new LinkedHashMap<>(opts);
    if (hasFeature("test")) {
      Map<String, Object> feature = new LinkedHashMap<>();
      if (Helpers.toMapAny(opts.get("feature")) != null) {
        feature.putAll(Helpers.toMapAny(opts.get("feature")));
      }
      Map<String, Object> test = jm("active", false);
      if (Helpers.toMapAny(feature.get("test")) != null) {
        test.putAll(Helpers.toMapAny(feature.get("test")));
      }
      feature.put("test", test);
      out.put("feature", feature);
    }
    out.put("test", jm("active", true));
    return out;
  }

  // A client the sweep cannot build leaves nothing swept: a harness error,
  // not a leak.
  static ${sdk} construct(Map<String, Object> opts) {
    try {
      return RunnerSupport.extendedClient(offline(opts));
    }
    catch (RuntimeException e) {
      throw new IllegalStateException(
          "clean harness: the client could not be constructed, so nothing was swept: "
          + e.getMessage(), e);
    }
  }

  static ${sdk} makeSdk(Scenario scenario, List<Sink> sinks, Map<String, Object> cleanopts,
      BaseFeature... extra) {
    return construct(makeOpts(scenario, sinks, cleanopts, extra));
  }

  static Map<String, Object> makeOpts(Scenario scenario, List<Sink> sinks,
      Map<String, Object> cleanopts, BaseFeature... extra) {
    Map<String, Object> feature = diagnostics(sinks);

    Map<String, Object> clean = jm("values", new ArrayList<Object>(VALUES));
    if (cleanopts != null) {
      clean.putAll(cleanopts);
    }

    List<Object> extend = new ArrayList<>();
    extend.add(new CaptureFeature(sinks));
    extend.addAll(Arrays.asList(extra));

    Map<String, Object> opts = RunnerSupport.credential(CANARY_CREDENTIAL, CANARY_SECRET);
    for (String[] record : RECORDS) {
      RunnerSupport.place(opts, RunnerSupport.settingPath(record[0]), record[1]);
    }
    opts.put("headers", jm("X-Custom-Token", CANARY_HEADER));
    opts.put("clean", clean);
    opts.put("feature", feature);
    opts.put("extend", extend);
    opts.put("utility", jm("fetcher", scenario.respond));
    return opts;
  }

  // Every diagnostic feature this SDK ships, on, with a capturing sink.
  static Map<String, Object> diagnostics(List<Sink> sinks) {
    Map<String, Object> feature = new LinkedHashMap<>();
    if (hasFeature("log")) {
      feature.put("log", jm("active", true));
    }
    if (hasFeature("debug")) {
      feature.put("debug", jm("active", true, "trace", true, "sink", capture(sinks, "debug")));
    }
    if (hasFeature("audit")) {
      feature.put("audit", jm("active", true, "sink", capture(sinks, "audit")));
    }
    if (hasFeature("telemetry")) {
      feature.put("telemetry", jm("active", true, "exporter", capture(sinks, "telemetry")));
    }
    if (hasFeature("cost")) {
      feature.put("cost", jm("active", true, "sink", capture(sinks, "cost")));
    }
    if (hasFeature("metrics")) {
      feature.put("metrics", jm("active", true));
    }
    if (hasFeature("clienttrack")) {
      feature.put("clienttrack", jm("active", true));
    }
    return feature;
  }

  // Every log line the log feature emits, whichever level it chooses.
  static Handler capture(List<Sink> sinks) {
    Logger logger = Logger.getLogger(LOGGER_NAME);
    Handler handler = new Handler() {
      @Override
      public void publish(LogRecord record) {
        forms(sinks, "log." + record.getLevel().getName().toLowerCase(java.util.Locale.ROOT), record.getMessage());
      }

      @Override
      public void flush() {}

      @Override
      public void close() {}
    };
    handler.setLevel(Level.ALL);
    logger.addHandler(handler);
    return handler;
  }

  static void release(Handler handler) {
    Logger.getLogger(LOGGER_NAME).removeHandler(handler);
  }

  /** One discovered operation: the client accessor, the entity method, and its match. */
  static final class Op {
    final Method accessor;
    final Method call;
    final Map<String, Object> match;
    // The point it was found by, and the media type that declares for a raw body.
    final Object point;
    final Object media;

    Op(Method accessor, Method call, Map<String, Object> match) {
      this(accessor, call, match, null);
    }

    Op(Method accessor, Method call, Map<String, Object> match, Object point) {
      this.accessor = accessor;
      this.call = call;
      this.match = match;
      this.point = point;
      this.media = Struct.getprop(Struct.getprop(point, "body"), "media", null);
    }

    // The same operation passing more data, as an upload passes its body.
    Op with(Map<String, Object> data) {
      Map<String, Object> more = new LinkedHashMap<>(this.match);
      more.putAll(data);
      return new Op(this.accessor, this.call, more, this.point);
    }
  }

  static Object invoke(${sdk} client, Op op, Map<String, Object> ctrl) throws Exception {
    return invokeOn(op.accessor.invoke(client, new Object[] {null}), op, ctrl);
  }

  static Object invokeOn(Object ent, Op op, Map<String, Object> ctrl) throws Exception {
    try {
      return op.call.invoke(ent, new LinkedHashMap<String, Object>(op.match), ctrl);
    }
    catch (InvocationTargetException ite) {
      Throwable cause = ite.getCause();
      if (cause instanceof Exception) {
        throw (Exception) cause;
      }
      throw ite;
    }
  }

  // Every path parameter an operation's points declare, filled in.
  static Map<String, Object> filled(String entname, String opname) {
    Map<String, Object> out = new LinkedHashMap<>();
    Object points = Struct.getpath(Config.sharedConfig(),
        List.of("entity", entname, "op", opname, "points"));
    if (!(points instanceof List)) {
      return out;
    }
    for (Object point : (List<Object>) points) {
      Object params = Struct.getpath(point, List.of("args", "params"));
      if (params instanceof List) {
        for (Object param : (List<Object>) params) {
          Object name = Struct.getprop(param, "name");
          if (name instanceof String) {
            out.put((String) name, "p1");
          }
        }
      }
    }
    return out;
  }

  // The client's entity accessors, by entity name.
  static Map<String, Method> accessors(${sdk} probe) {
    Map<String, Method> accessors = new TreeMap<>();
    for (Method m : probe.getClass().getMethods()) {
      if (1 != m.getParameterCount() || !Map.class.isAssignableFrom(m.getParameterTypes()[0])) {
        continue;
      }
      if (!Entity.class.isAssignableFrom(m.getReturnType())) {
        continue;
      }
      String entname;
      try {
        entname = ((Entity) m.invoke(probe, new Object[] {null})).getName();
      }
      catch (Exception e) {
        continue;
      }
      if (null != entname && !entname.isEmpty()) {
        accessors.put(entname, m);
      }
    }
    return accessors;
  }

  // The first operation that completes against a plain 200: with no
  // arguments, else with every path parameter its points declare filled in.
  // With data asked for, the first whose answer the SDK reads.
  static Op usableOp(boolean data) {
    Utility.FetcherFn ok = (ctx, url, fetchdef) -> response(200, jm("id", "i1"), null);
    Map<String, Object> plainOpts = RunnerSupport.credential(CANARY_CREDENTIAL);
    plainOpts.put("utility", jm("fetcher", ok));

    ${sdk} probe = construct(plainOpts);

    for (Map.Entry<String, Method> e : accessors(probe).entrySet()) {
      Object ent;
      try {
        ent = e.getValue().invoke(probe, new Object[] {null});
      }
      catch (Exception ex) {
        continue;
      }
      for (String opname : List.of("list", "load", "create", "update", "patch", "remove")) {
        Method call;
        try {
          call = ent.getClass().getMethod(opname, Map.class, Map.class);
        }
        catch (NoSuchMethodException ex) {
          continue;
        }
        if (data && RAW_ANSWERS.contains(e.getKey() + "." + opname)) {
          continue;
        }
        List<Map<String, Object>> matches =
            List.of(new LinkedHashMap<>(), filled(e.getKey(), opname));
        for (Map<String, Object> match : matches) {
          Op op = new Op(e.getValue(), call, match);
          try {
            invoke(construct(plainOpts), op, new LinkedHashMap<>());
            return op;
          }
          catch (Exception ex) {
            continue;
          }
        }
      }
    }
    return null;
  }

  // Nothing usable is a visible skip; the lane then misses the swept line.
  static Op usableOrSkip() {
    Op op = usableOp(false);
    assumeTrue(op != null, NO_OP);
    return op;
  }

  static Op answeringOrSkip() {
    Op op = usableOp(true);
    assumeTrue(op != null, NO_ANSWER);
    return op;
  }

  // The first operation with a point that is wanted, with every path
  // parameter of that point filled in.
  static Op pointOp(BiPredicate<Object, String> wanted) {
    ${sdk} probe = construct(RunnerSupport.credential(CANARY_CREDENTIAL));
    for (Map.Entry<String, Method> e : accessors(probe).entrySet()) {
      Map<String, Object> opdefs = Helpers.toMapAny(Struct.getpath(Config.sharedConfig(),
          List.of("entity", e.getKey(), "op")));
      if (opdefs == null) {
        continue;
      }
      for (String opname : new TreeSet<>(opdefs.keySet())) {
        Object points = Struct.getprop(opdefs.get(opname), "points");
        if (!(points instanceof List)) {
          continue;
        }
        for (Object point : (List<Object>) points) {
          if (!wanted.test(point, opname)) {
            continue;
          }
          Map<String, Object> match = new LinkedHashMap<>();
          Object params = Struct.getpath(point, List.of("args", "params"));
          if (params instanceof List) {
            for (Object param : (List<Object>) params) {
              Object name = Struct.getprop(param, "name");
              if (name instanceof String) {
                match.put((String) name, "p1");
              }
            }
          }
          Object exist = Struct.getprop(Struct.getprop(point, "select"), "exist", null);
          if (exist instanceof List) {
            for (Object key : (List<Object>) exist) {
              match.putIfAbsent(String.valueOf(key), "p1");
            }
          }
          Object action = Struct.getprop(Struct.getprop(point, "select"), "$action", null);
          if (action != null) {
            match.put("$action", action);
          }
          try {
            Object ent = e.getValue().invoke(probe, new Object[] {null});
            return new Op(e.getValue(), ent.getClass().getMethod(opname, Map.class, Map.class),
                match, point);
          }
          catch (Exception ex) {
            // an operation the entity does not expose cannot be driven
          }
        }
      }
    }
    return null;
  }

  // A write that sends a raw body the model marks binary.
  static Op binaryOp() {
    return pointOp((point, op) -> List.of("create", "patch", "update").contains(op)
        && "raw".equals(Struct.getpath(point, List.of("body", "kind")))
        && Boolean.TRUE.equals(Struct.getpath(point, List.of("body", "binary"))));
  }

  // An SDK without such a write is a visible skip, which prints no content line.
  static Op binaryOrSkip() {
    Op op = binaryOp();
    if (null == op) {
      assertFalse(NO_BODY.isEmpty(),
          "a write of this SDK sends a binary body, and no accessor reaches it");
      assumeTrue(false, NO_BODY);
    }
    return op;
  }

  // One whose answer hands out a link to a file.
  static Op linkOp() {
    return pointOp((point, op) -> Struct.getprop(point, "links") instanceof List);
  }

  // The entity that a call resolves to is the caller's data, not a diagnostic.
  static List<Sink> withoutResult(List<Sink> sinks) {
    List<Sink> left = new ArrayList<>(sinks);
    left.removeIf((s) -> s.name.startsWith("result:"));
    return left;
  }

  // What the transport was handed, as text.
  static String sentText(Object body) throws Exception {
    if (body instanceof InputStream) {
      body = ((InputStream) body).readAllBytes();
    }
    return body instanceof byte[]
        ? new String((byte[]) body, StandardCharsets.UTF_8) : String.valueOf(body);
  }

  static Object body(Object record) {
    Map<String, Object> m = Helpers.toMapAny(record);
    return m == null ? null : m.get("body");
  }

  static Exception drive(${sdk} sdk, Op op, Map<String, Object> ctrl, List<Sink> sinks) {
    // A caller may keep the record it passed rather than read ctrl's entry.
    Object held = ctrl.get("explain");
    Object ent = null;
    Object out = null;
    Exception err = null;
    try {
      ent = op.accessor.invoke(sdk, new Object[] {null});
      out = invokeOn(ent, op, ctrl);
    }
    catch (Exception e) {
      err = e;
    }
    if (err != null) {
      forms(sinks, "error", err);
    }
    if (out != null) {
      forms(sinks, "result", out);
    }
    // Raw, as a caller copying the match into another query reads it.
    if (ent instanceof Entity) {
      forms(sinks, "match", ((Entity) ent).match());
    }
    if (ctrl.get("explain") != null) {
      forms(sinks, "explain", ctrl.get("explain"));
    }
    if (held != null && held != ctrl.get("explain")) {
      forms(sinks, "explain:held", held);
    }
    return err;
  }

  // A capability URL: another origin's presigned address, with a marker in
  // its path and in a query value.
  static final String CAP_HOST = "files.example.net";
  static final String CAP_PATH = "CANARY-CAPPATH-r6t1y8u3i5";
  static final String CAP_SIG = "CANARY-CAPSIG-o2p7a4s9d3";
  // What a signed URL states beside its signature, which no mask may hide.
  static final List<String> PLAIN =
      List.of("host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin");
  static final String CAPABILITY = capability();

  static String capability() {
    StringBuilder href = new StringBuilder(
        "https://" + CAP_HOST + "/" + CAP_PATH + "/object.bin?sig=" + CAP_SIG);
    for (String word : PLAIN) {
      href.append("&x").append(PLAIN.indexOf(word)).append("=")
          .append(URLEncoder.encode(word, StandardCharsets.UTF_8).replace("+", "%20"));
    }
    return href.toString();
  }

  static final String NO_SLOT = "this SDK declares no binary slot";

  static boolean slotSkipSaid = false;

  static final List<String> CAP_FORMS = new ArrayList<>();

  static {
    for (String v : List.of(CAP_PATH, CAP_SIG)) {
      CAP_FORMS.add(v);
      CAP_FORMS.add(base64(v));
      CAP_FORMS.add(URLEncoder.encode(v, StandardCharsets.UTF_8));
    }
  }

  static List<String> capabilityLeaks(String text) {
    List<String> out = new ArrayList<>();
    for (String f : CAP_FORMS) {
      if (text.contains(f)) {
        out.add(f);
      }
    }
    return out;
  }

  // The texts a client masks that are ones the capability URL holds.
  static List<String> kept(${sdk} sdk) {
    List<String> out = new ArrayList<>((List<String>) sdk.getRootCtx().cleancfg.get("values"));
    out.removeIf((text) -> !CAPABILITY.contains(text)
        && PLAIN.stream().noneMatch((held) -> held.contains(text)));
    return out;
  }

  // A response transform that takes a part of the body.
  static final Pattern BODY_PART = Pattern.compile("\`body\\\\.(.+)\`");

  // An answer that holds the link wherever the point says one stands, in the
  // record its response transform takes.
  static Scenario linkScenario(Op op, int status) {
    Map<String, Object> record = jm("id", "i1");
    Map<String, Object> headers = new LinkedHashMap<>();
    for (Object link : (List<Object>) Struct.getprop(op.point, "links")) {
      String at = String.valueOf(Struct.getprop(link, "url"));
      if (at.startsWith("header:")) {
        // Another URL than the record's, which its mask would hide.
        headers.put(at.substring(7).toLowerCase(Locale.ROOT),
            CAPABILITY.replace(CAP_HOST, "other.example.net"));
      }
      else {
        RunnerSupport.place(record, at, CAPABILITY);
      }
    }
    Object answer = "list".equals(op.call.getName()) ? new ArrayList<>(List.of(record)) : record;
    Matcher part = BODY_PART.matcher(
        String.valueOf(Struct.getpath(op.point, List.of("transform", "res"))));
    Map<String, Object> whole = new LinkedHashMap<>();
    if (part.matches()) {
      RunnerSupport.place(whole, part.group(1), answer);
    }
    return new Scenario("link", (ctx, url, fetchdef) ->
        response(status, whole.isEmpty() ? answer : whole, headers));
  }

  /** One transfer this SDK can make: a slot's read or a slot's write. */
  static final class Slot {
    final Method accessor;
    final String slot;
    final String way;
    final Map<String, Object> match;
    final String media;

    Slot(Method accessor, String slot, String way, Map<String, Object> match, String media) {
      this.accessor = accessor;
      this.slot = slot;
      this.way = way;
      this.match = match;
      this.media = media;
    }
  }

  static List<Slot> binarySlots() {
    ${sdk} probe = construct(RunnerSupport.credential(CANARY_CREDENTIAL));
    List<Slot> out = new ArrayList<>();
    for (Map.Entry<String, Method> e : accessors(probe).entrySet()) {
      boolean handled;
      try {
        handled = Arrays.stream(e.getValue().invoke(probe, new Object[] {null})
            .getClass().getMethods()).anyMatch((m) -> "binary".equals(m.getName()));
      }
      catch (Exception ex) {
        continue;
      }
      Map<String, Object> opdefs = Helpers.toMapAny(Struct.getpath(Config.sharedConfig(),
          List.of("entity", e.getKey(), "op")));
      if (!handled || opdefs == null) {
        continue;
      }
      // As the generator defines a slot: an unnamed write is one only beside an
      // unnamed read, and a slot is written by its first writer.
      List<String> reads = new ArrayList<>();
      List<String> written = new ArrayList<>();
      for (String opname : List.of("load", "update", "patch", "create")) {
        Object points = Struct.getprop(opdefs.get(opname), "points");
        if (!(points instanceof List)) {
          continue;
        }
        for (Object point : (List<Object>) points) {
          Object res = Struct.getprop(point, "response");
          Object body = Struct.getprop(point, "body");
          Object action = Struct.getprop(Struct.getprop(point, "select"), "$action", null);
          String slotname = action instanceof String ? (String) action : "";
          boolean read = "load".equals(opname) && "raw".equals(Struct.getprop(res, "kind"))
              && Boolean.TRUE.equals(Struct.getprop(res, "binary"));
          boolean write = !"load".equals(opname) && "raw".equals(Struct.getprop(body, "kind"))
              && Boolean.TRUE.equals(Struct.getprop(body, "binary"))
              && !written.contains(slotname) && (!"".equals(slotname) || reads.contains(""));
          if (read) {
            reads.add(slotname);
          }
          if (write) {
            written.add(slotname);
          }
          if (!read && !write) {
            continue;
          }
          Map<String, Object> match = new LinkedHashMap<>();
          Object params = Struct.getpath(point, List.of("args", "params"));
          if (params instanceof List) {
            for (Object param : (List<Object>) params) {
              Object name = Struct.getprop(param, "name");
              if (name instanceof String) {
                match.put((String) name, "p1");
              }
            }
          }
          Object exist = Struct.getprop(Struct.getprop(point, "select"), "exist", null);
          if (exist instanceof List) {
            for (Object key : (List<Object>) exist) {
              match.putIfAbsent(String.valueOf(key), "p1");
            }
          }
          Object media = Struct.getprop(read ? res : body, "media", null);
          out.add(new Slot(e.getValue(), slotname, read ? "read" : "write", match,
              media instanceof String ? (String) media : null));
        }
      }
    }
    return out;
  }

  /** What the other origin answers once the redirect is followed. */
  static final class Far {
    final String name;
    final int status;

    Far(String name, int status) {
      this.name = name;
      this.status = status;
    }
  }

  static final List<Far> FAR = List.of(new Far("ok", 200), new Far("denied", 403),
      new Far("transport", 0));

  // The JDK client, scripted: the API redirects every transfer to the
  // capability URL, and that origin answers as far does. The redirect is
  // followed only by the SDK's own transport, which reaches the network
  // through this client, so it stands in for it.
  static final class StubClient extends HttpClient {
    final Far far;
    final Slot slot;
    final List<String> hops;

    StubClient(Far far, Slot slot, List<String> hops) {
      this.far = far;
      this.slot = slot;
      this.hops = hops;
    }

    @Override
    public <T> HttpResponse<T> send(HttpRequest req, HttpResponse.BodyHandler<T> handler)
        throws IOException {
      String href = req.uri().toString();
      this.hops.add(href);
      int status;
      Map<String, List<String>> headers = new TreeMap<>();
      byte[] body = new byte[0];
      if (!href.startsWith("https://" + CAP_HOST + "/")) {
        status = "GET".equals(req.method()) ? 302 : 307;
        headers.put("location", List.of(CAPABILITY));
      }
      else if (0 == this.far.status) {
        throw new IOException("fetch failed (URL was: " + href + ")");
      }
      else {
        status = this.far.status;
        boolean bytes = 200 == status && "read".equals(this.slot.way);
        headers.put("content-type", List.of(bytes && this.slot.media != null
            ? this.slot.media : "application/json"));
        headers.put("content-location", List.of(href));
        body = (bytes ? CONTENT : 200 == status ? Struct.jsonify(jm("id", "p1"))
            : Struct.jsonify(jm("error", "signature expired", "url", href)))
            .getBytes(StandardCharsets.UTF_8);
      }
      HttpHeaders hh = HttpHeaders.of(headers, (k, v) -> true);
      final int code = status;
      HttpResponse.BodySubscriber<T> sub = handler.apply(new HttpResponse.ResponseInfo() {
        public int statusCode() {
          return code;
        }

        public HttpHeaders headers() {
          return hh;
        }

        public HttpClient.Version version() {
          return HttpClient.Version.HTTP_1_1;
        }
      });
      final byte[] content = body;
      sub.onSubscribe(new Flow.Subscription() {
        boolean done;

        public void request(long n) {
          if (this.done) {
            return;
          }
          this.done = true;
          if (0 < content.length) {
            sub.onNext(List.of(ByteBuffer.wrap(content)));
          }
          sub.onComplete();
        }

        public void cancel() {
          this.done = true;
        }
      });
      T value = sub.getBody().toCompletableFuture().join();
      return new HttpResponse<T>() {
        public int statusCode() {
          return code;
        }

        public HttpRequest request() {
          return req;
        }

        public Optional<HttpResponse<T>> previousResponse() {
          return Optional.empty();
        }

        public HttpHeaders headers() {
          return hh;
        }

        public T body() {
          return value;
        }

        public Optional<SSLSession> sslSession() {
          return Optional.empty();
        }

        public URI uri() {
          return req.uri();
        }

        public HttpClient.Version version() {
          return HttpClient.Version.HTTP_1_1;
        }
      };
    }

    @Override
    public <T> CompletableFuture<HttpResponse<T>> sendAsync(HttpRequest req,
        HttpResponse.BodyHandler<T> handler) {
      try {
        return CompletableFuture.completedFuture(send(req, handler));
      }
      catch (IOException | RuntimeException e) {
        return CompletableFuture.failedFuture(e);
      }
    }

    @Override
    public <T> CompletableFuture<HttpResponse<T>> sendAsync(HttpRequest req,
        HttpResponse.BodyHandler<T> handler, HttpResponse.PushPromiseHandler<T> push) {
      return sendAsync(req, handler);
    }

    public Optional<CookieHandler> cookieHandler() {
      return Optional.empty();
    }

    public Optional<Duration> connectTimeout() {
      return Optional.empty();
    }

    public HttpClient.Redirect followRedirects() {
      return HttpClient.Redirect.NEVER;
    }

    public Optional<ProxySelector> proxy() {
      return Optional.empty();
    }

    public SSLContext sslContext() {
      return null;
    }

    public SSLParameters sslParameters() {
      return new SSLParameters();
    }

    public Optional<Authenticator> authenticator() {
      return Optional.empty();
    }

    public HttpClient.Version version() {
      return HttpClient.Version.HTTP_1_1;
    }

    public Optional<Executor> executor() {
      return Optional.empty();
    }
  }

  // The transport's client for a request with no proxy and no TLS trust.
  static final String DIRECT_CLIENT = "\\n\\n";

  static Exception withClient(HttpClient client, Supplier<Exception> fn) throws Exception {
    Field field = Class.forName("${jp}.utility.Fetcher").getDeclaredField("CLIENTS");
    field.setAccessible(true);
    Map<String, HttpClient> clients = (Map<String, HttpClient>) field.get(null);
    HttpClient was = clients.put(DIRECT_CLIENT, client);
    try {
      return fn.get();
    }
    finally {
      if (was == null) {
        clients.remove(DIRECT_CLIENT);
      }
      else {
        clients.put(DIRECT_CLIENT, was);
      }
    }
  }

  // Asks each call, once it has its answer, whether it hides the plain words.
  public static final class PlainFeature extends BaseFeature {
    final List<String> seen;

    PlainFeature(List<String> seen) {
      super("plain", "0.0.1", true);
      this.seen = seen;
    }

    @Override
    public void preResponse(Context ctx) {
      this.seen.add(String.valueOf(ctx.utility.clean.apply(ctx, String.join(" ", PLAIN))));
    }
  }

  // A live client, as a transfer's redirect is followed only live; the other
  // origin is one a write may follow to when listed.
  static ${sdk} capabilitySdk(List<Sink> sinks, boolean listed, Map<String, Object> cleanopts,
      BaseFeature... extra) {
    Map<String, Object> feature = diagnostics(sinks);
    feature.put("binary", jm("active", false,
        "hosts", new ArrayList<Object>(listed ? List.of(CAP_HOST) : List.of())));
    // Live, a signing scheme is refused without its feature.
    if (SIGNS) {
      feature.put("hmac", jm("active", true));
    }
    Map<String, Object> clean = jm("values", new ArrayList<Object>(VALUES));
    if (cleanopts != null) {
      clean.putAll(cleanopts);
    }
    List<Object> extend = new ArrayList<>();
    extend.add(new CaptureFeature(sinks));
    extend.addAll(Arrays.asList(extra));
    Map<String, Object> opts = RunnerSupport.credential(CANARY_CREDENTIAL, CANARY_SECRET);
    opts.put("base", "https://api.example.test");
    opts.put("feature", feature);
    opts.put("extend", extend);
    opts.put("clean", clean);
    return RunnerSupport.extendedClient(opts);
  }

  static Exception transfer(${sdk} sdk, Slot slot, Map<String, Object> ctrl, List<Sink> sinks) {
    Object held = ctrl.get("explain");
    Entity ent = null;
    Object out = null;
    Exception err = null;
    try {
      ent = (Entity) slot.accessor.invoke(sdk, new Object[] {null});
      ent.data(new LinkedHashMap<String, Object>(slot.match));
      ent.match(new LinkedHashMap<String, Object>(slot.match));
      // Reached by reflection: an SDK with no slot has no handle class.
      Object handle = "".equals(slot.slot)
          ? ent.getClass().getMethod("binary").invoke(ent)
          : ent.getClass().getMethod("binary", String.class).invoke(ent, slot.slot);
      out = "read".equals(slot.way)
          ? handle.getClass().getMethod("bytes", Map.class, Map.class).invoke(handle, null, ctrl)
          : handle.getClass().getMethod("put", Object.class, Map.class, Map.class)
              .invoke(handle, CONTENT_BYTES.clone(), null, ctrl);
    }
    catch (InvocationTargetException ite) {
      err = ite.getCause() instanceof Exception ? (Exception) ite.getCause() : ite;
    }
    catch (Exception e) {
      err = e;
    }
    if (err != null) {
      forms(sinks, "error", err);
    }
    if (out != null) {
      forms(sinks, "result", out);
    }
    if (ent != null) {
      forms(sinks, "match", ent.match());
    }
    if (ctrl.get("explain") != null) {
      forms(sinks, "explain", ctrl.get("explain"));
    }
    if (held != null && held != ctrl.get("explain")) {
      forms(sinks, "explain:held", held);
    }
    forms(sinks, "sdk", sdk);
    return err;
  }

  // No slot is a visible skip, said once, with the capability line at zero.
  static List<Slot> slotsOrSkip() {
    List<Slot> slots = binarySlots();
    if (slots.isEmpty()) {
      if (!slotSkipSaid) {
        slotSkipSaid = true;
        System.out.println("clean: capability skipped, " + NO_SLOT);
        System.out.println("clean: capability swept 0 surface(s), 0 leak(s)");
      }
    }
    assumeTrue(!slots.isEmpty(), NO_SLOT);
    return slots;
  }

  @Test
  public void noCredentialLeavesTheSdkInAnyForm() throws Exception {
    Op op = usableOrSkip();

    List<Sink> sinks = new ArrayList<>();
    Map<String, Exception> errors = new LinkedHashMap<>();
    Map<String, Map<String, Object>> explains = new LinkedHashMap<>();
    List<String> numbered = new ArrayList<>();
    Object named = null;

    Handler handler = capture(sinks);
    try {
      for (Scenario scenario : SCENARIOS) {
        for (String variant : List.of("throw", "explain", "nothrow")) {
          Map<String, Object> ctrl = new LinkedHashMap<>();
          if (!"throw".equals(variant)) {
            ctrl.put("explain", new LinkedHashMap<String, Object>());
          }
          if ("nothrow".equals(variant)) {
            ctrl.put("throw", false);
          }
          ${sdk} sdk = makeSdk(scenario, sinks, null);
          Exception err = drive(sdk, op, ctrl, sinks);
          String key = scenario.name + "/" + variant;
          if (err != null) {
            errors.put(key, err);
          }
          if (ctrl.get("explain") != null) {
            explains.put(key, (Map<String, Object>) ctrl.get("explain"));
          }
          forms(sinks, "sdk", sdk);
        }
      }

      // A name given at run time replaces the declared one: the match leaves
      // out whichever name prepareAuth placed. A set of several schemes
      // takes no name.
      if (Option.setSchemes(RunnerSupport.setOf(null)).size() < 2) {
        Map<String, Object> renamed = makeOpts(SCENARIOS.get(0), sinks, null);
        renamed.put("auth", jm("name", "zzcred"));
        drive(construct(renamed), op, new LinkedHashMap<>(), sinks);
      }

      // No clean option at all: the schema defaults still apply.
      Map<String, Object> bareOpts = RunnerSupport.credential(CANARY_CREDENTIAL, CANARY_SECRET);
      bareOpts.put("headers", jm("X-Custom-Token", CANARY_HEADER));
      bareOpts.put("utility", jm("fetcher", SCENARIOS.get(1).respond));
      ${sdk} bare = construct(bareOpts);
      assertNotNull(drive(bare, op, new LinkedHashMap<>(), sinks), "the 404 should fail");

      // A credential mistyped as a map is rejected by validation, whose
      // message quotes the value it rejected; with and without a clean block.
      if (!KEYS.isEmpty()) {
        for (Map<String, Object> cleanblock : List.of(
            jm("clean", jm("values", new ArrayList<Object>(List.of(CANARY_VALUE)))), jm())) {
          Map<String, Object> opts = RunnerSupport.credential(jm("value", CANARY_CREDENTIAL));
          opts.putAll(cleanblock);
          RuntimeException rejected = null;
          try {
            new ${sdk}(RunnerSupport.atPath(offline(opts)));
          }
          catch (RuntimeException e) {
            rejected = e;
          }
          assertNotNull(rejected, "a credential mistyped as a map should be rejected");
          forms(sinks, "rejected", rejected);
        }

        // A number is registered as the text the refusal quotes it in.
        for (Object number : List.of(918273645, 0.00005)) {
          try {
            new ${sdk}(RunnerSupport.atPath(offline(RunnerSupport.credential(number))));
          }
          catch (RuntimeException e) {
            numbered.add(String.valueOf(e.getMessage()));
          }
        }
      }

      for (boolean unexpected : new boolean[] {false, true}) {
        ${sdk} hooked = makeSdk(SCENARIOS.get(0), sinks, null, new ThrowFeature(unexpected));
        assertNotNull(drive(hooked, op, jm("explain", new LinkedHashMap<String, Object>()), sinks),
            "the throwing hook should fail the operation");
      }

      // Iterating a stream runs inside the same catch path as the operation,
      // and the explain record the caller passed is cleaned however it ends.
      Map<String, BaseFeature[]> streams = new LinkedHashMap<>();
      streams.put("stream", new BaseFeature[] {new StreamThrowFeature()});
      streams.put("stream-ok", new BaseFeature[] {new StreamOkFeature()});
      streams.put("stream-plain", new BaseFeature[] {});
      for (Map.Entry<String, BaseFeature[]> entry : streams.entrySet()) {
        String name = entry.getKey();
        SdkEntity streamed = (SdkEntity) op.accessor.invoke(
            makeSdk(SCENARIOS.get(0), sinks, null, entry.getValue()), new Object[] {null});
        Map<String, Object> explain = new LinkedHashMap<>();
        RuntimeException streamerr = null;
        try {
          streamed.stream(op.call.getName(), jm("reqmatch", new LinkedHashMap<>(op.match)),
              jm("ctrl", jm("explain", explain))).forEach(item -> { });
        }
        catch (RuntimeException e) {
          streamerr = e;
        }
        assertEquals("stream".equals(name), streamerr != null, name + ": only the failing stream throws");
        if (streamerr != null) {
          forms(sinks, name, streamerr);
        }
        assertTrue(!explain.isEmpty(), name + ": the explain record was not filled");
        forms(sinks, name + ":explain", explain);
      }

      // The raw path returns its failure rather than throwing it.
      Map<String, Object> raw = makeSdk(SCENARIOS.get(3), sinks, null).direct(jm("path", "raw"));
      assertTrue(Boolean.FALSE.equals(raw.get("ok")) && raw.get("err") instanceof Throwable,
          "a transport failure should fail direct() with an error");
      forms(sinks, "direct", raw.get("err"));

      // A registered value used as a property name is masked; names that
      // mask alike are kept apart.
      ${sdk} probe = makeSdk(SCENARIOS.get(0), sinks, null);
      named = probe.getUtility().clean.apply(probe.getRootCtx(),
          jm(CANARY_VALUE, 1, CANARY_HEADER, 2, "plain", 3));
      forms(sinks, "named", named);
    }
    finally {
      release(handler);
    }

    // The clean registry holds every credential in plain form, and is no option.
    Map<String, Object> held = RunnerSupport.atHome(
        construct(RunnerSupport.credential(CANARY_CREDENTIAL)).options());
    String heldjson = Struct.jsonify(plain(held, 0, new IdentityHashMap<>()));
    if (!KEYS.isEmpty()) {
      assertEquals(CANARY_CREDENTIAL, RunnerSupport.walk(held, KEYS.get(0)),
          "options does not hold the credential the caller set: " + heldjson);
    }
    assertEquals(List.of(), leaks(heldjson.replaceFirst(
        java.util.regex.Pattern.quote("\\"" + CANARY_CREDENTIAL + "\\""), "")),
        "options carries a credential beyond the option the caller set: " + heldjson);

    List<String> leaked = new ArrayList<>();
    for (Sink s : sinks) {
      List<String> found = leaks(s.text);
      if (!found.isEmpty()) {
        leaked.add(s.name + " [" + String.join(", ", found) + "]");
      }
    }

    System.out.println("clean: swept " + sinks.size() + " surface(s), " + leaked.size() + " leak(s)");
    List<String> paths = new ArrayList<>();
    for (String[] record : RECORDS) {
      paths.add(RunnerSupport.pathOf(record[0]));
    }
    System.out.println("clean: " + paths.size() + " other credential record(s) carried a canary"
        + (paths.isEmpty() ? "" : ": " + String.join(", ", paths)));

    assertEquals(0, leaked.size(), "credential leaked through: " + String.join("; ", leaked));

    if (!KEYS.isEmpty()) {
      assertEquals(2, numbered.size());
      for (String text : numbered) {
        assertTrue(text.contains(MASK) && !text.matches("(?is).*(918273645|5.0e-5|0.00005).*"),
            "a numeric credential: " + text);
      }
    }
    assertEquals(jm(MASK, 1, MASK + "#1", 2, "plain", 3), named);

    // The positive half: the slot the credential travelled in is masked,
    // and an unregistered token in a response header is masked by name.
    Exception notfound = errors.get("notfound/throw");
    assertNotNull(notfound, "the 404 scenario must throw");
    assertTrue(notfound instanceof SdkError, "the 404 scenario must throw the SDK error: " + notfound);
    SdkError sdkerr = (SdkError) notfound;
    assertEquals(404, sdkerr.status);
    Map<String, Object> spec = Helpers.toMapAny(sdkerr.spec);
    assertNotNull(spec, "the error should carry the cleaned spec as a map");
    if (!AUTH_SUPPRESSED && !SIGNS) {
      if ("query".equals(AUTH_WHERE)) {
        assertEquals(MASK, header(spec.get("query"), AUTH_NAME));
      }
      else if ("cookie".equals(AUTH_WHERE)) {
        String cookie = String.valueOf(header(spec.get("headers"), "cookie"));
        assertTrue(cookie.contains(MASK), "cookie: " + cookie);
      }
      else {
        String cred = String.valueOf(header(spec.get("headers"), AUTH_NAME));
        assertTrue(cred.endsWith(MASK), AUTH_NAME + ": " + cred);
      }
    }
    assertEquals(MASK, header(spec.get("headers"), "x-custom-token"));

    Map<String, Object> explained = explains.get("ok/explain");
    assertNotNull(explained);
    Map<String, Object> result = Helpers.toMapAny(explained.get("result"));
    assertNotNull(result, "the explain record should carry the result");
    assertEquals(MASK, header(result.get("headers"), "x-session-token"));
  }

  @Test
  public void theSweepCanSeeALeakCleanSwitchedOffShowsTheCredential() {
    Op op = usableOrSkip();

    List<Sink> sinks = new ArrayList<>();
    ${sdk} sdk = makeSdk(SCENARIOS.get(1), sinks, jm("active", false));
    Exception err = drive(sdk, op, new LinkedHashMap<>(), sinks);
    assertNotNull(err);

    // Explaining a failure must not cost it its error.
    Exception explained = drive(makeSdk(SCENARIOS.get(1), new ArrayList<>(), jm("active", false)), op,
        jm("explain", new LinkedHashMap<String, Object>()), new ArrayList<>());
    assertEquals(err.getMessage(), explained == null ? null : explained.getMessage(),
        "with clean off, explain lost the error");

    int leaked = 0;
    for (Sink s : sinks) {
      if (!leaks(s.text).isEmpty()) {
        leaked++;
      }
    }
    assertTrue(0 < leaked, "with clean off, nothing showed the canary: the sweep is blind");

    if (!AUTH_SUPPRESSED && !SIGNS) {
      assertTrue(err instanceof SdkError, "expected the SDK error: " + err);
      String text = Struct.jsonify(plain(((SdkError) err).spec, 0, new IdentityHashMap<>()));
      // Of two schemes that share a name, only the later one's value goes out.
      boolean carries = text.contains(CANARY_CREDENTIAL) || text.contains(CANARY_SECRET)
          || text.contains(base64(CANARY_CREDENTIAL + ":" + CANARY_SECRET));
      for (String[] record : RECORDS) {
        carries = carries || text.contains(record[1]);
      }
      assertTrue(carries, "the raw spec should carry the credential when clean is off");
    }
  }

  @Test
  public void noBodyOfBytesLeavesTheSdkInAnyForm() throws Exception {
    Op op = binaryOrSkip();

    List<Sink> sinks = new ArrayList<>();
    Map<String, Object> sent = new LinkedHashMap<>();
    Map<String, Exception> errors = new LinkedHashMap<>();
    Map<String, Map<String, Object>> explains = new LinkedHashMap<>();

    Handler handler = capture(sinks);
    try {
      for (Map.Entry<String, Supplier<Object>> carrier : CARRIERS.entrySet()) {
        for (Scenario scenario : SCENARIOS.subList(0, 4)) {
          for (String variant : List.of("throw", "explain", "nothrow")) {
            String key = carrier.getKey() + "/" + scenario.name + "/" + variant;
            // The transport is where the bytes are meant to arrive, whole.
            Scenario seen = new Scenario(scenario.name, (ctx, url, fetchdef) -> {
              sent.put(key, fetchdef.get("body"));
              return scenario.respond.fetch(ctx, url, fetchdef);
            });
            Map<String, Object> ctrl = new LinkedHashMap<>();
            if (!"throw".equals(variant)) {
              ctrl.put("explain", new LinkedHashMap<String, Object>());
            }
            if ("nothrow".equals(variant)) {
              ctrl.put("throw", false);
            }
            ${sdk} sdk = makeSdk(seen, sinks, null);
            Exception err = drive(sdk, op.with(jm("$body", carrier.getValue().get())), ctrl, sinks);
            if (err != null) {
              errors.put(key, err);
            }
            if (ctrl.get("explain") != null) {
              explains.put(key, (Map<String, Object>) ctrl.get("explain"));
            }
            forms(sinks, "sdk", sdk);
          }
        }
      }
    }
    finally {
      release(handler);
    }

    List<String> leaked = new ArrayList<>();
    for (Sink s : sinks) {
      List<String> found = contentLeaks(s.text);
      if (!found.isEmpty()) {
        leaked.add(s.name + " [" + String.join(", ", found) + "]");
      }
    }

    System.out.println("clean: content swept " + sinks.size() + " surface(s), "
        + leaked.size() + " leak(s)");

    assertEquals(0, leaked.size(), "a body of bytes leaked through: " + String.join("; ", leaked));

    // The positive half: where the body was, what describes it now is, and
    // the request is untouched. A stream is read into bytes before the
    // request is built, so its body is described as bytes too.
    Map<String, Object> desc =
        jm("binary$", "bytes", "size", CONTENT_BYTES.length, "type", op.media);
    for (String carrier : CARRIERS.keySet()) {
      assertEquals(CONTENT, sentText(sent.get(carrier + "/notfound/throw")),
          carrier + ": the transport was handed something else");
      Exception failed = errors.get(carrier + "/notfound/throw");
      assertTrue(failed instanceof SdkError,
          carrier + ": the 404 scenario must throw the SDK error: " + failed);
      assertEquals(desc, body(((SdkError) failed).spec), carrier + ": the thrown spec");
      assertEquals(CONTENT, sentText(((SdkError) failed).ctx().spec.body),
          carrier + ": the live request was changed");
      Map<String, Object> explained = explains.get(carrier + "/ok/explain");
      assertNotNull(explained, carrier + ": the explain record");
      assertEquals(desc, body(explained.get("spec")), carrier + ": the explain record");
      // The explained fetch keeps the size of what was sent, never the body.
      Map<String, Object> fetched = Helpers.toMapAny(explained.get("fetchdef"));
      assertFalse(fetched.containsKey("body"), carrier + ": the explained fetch keeps the body");
      assertEquals(CONTENT_BYTES.length, fetched.get("bodySize"), carrier + ": the explained fetch");
    }

    // By type, wherever it sits and whatever the operation: a stream is
    // described without being read, and a sensitive name still masks.
    Map<String, Object> bytes = jm("binary$", "bytes", "size", CONTENT_BYTES.length);
    ${sdk} probe = makeSdk(SCENARIOS.get(0), new ArrayList<>(), null);
    InputStream unread = new ByteArrayInputStream(CONTENT_BYTES);
    assertEquals(
        jm("upload", jm("binary$", "stream"), "parts", List.of(bytes), "token", MASK),
        probe.getUtility().clean.apply(probe.getRootCtx(), jm("upload", unread,
            "parts", List.of(CONTENT_BYTES.clone()), "token", CONTENT_BYTES.clone())));
    assertEquals(CONTENT_BYTES.length, unread.available(), "clean read from the stream");

    // An error is cleaned in place, and what it holds is described.
    SdkError held = new SdkError("held", "upload failed", null);
    held.spec = jm("body", CONTENT_BYTES.clone());
    held.result = CONTENT_BYTES.clone();
    assertTrue(held == probe.getUtility().clean.apply(probe.getRootCtx(), held));
    assertEquals(jm("body", bytes), held.spec);
    assertEquals(bytes, held.result);

    // By the model: the body is described wherever it sits in what is
    // cleaned, other text stays, and a string cleaned alone stays a string.
    Context opctx = ((SdkError) errors.get("String/notfound/throw")).ctx();
    assertEquals(jm("held", List.of(desc), "note", "kept"),
        opctx.utility.clean.apply(opctx, jm("held", List.of(CONTENT), "note", "kept")));
    assertEquals(CONTENT, opctx.utility.clean.apply(opctx, CONTENT));
    assertEquals(jm("held", CONTENT),
        probe.getUtility().clean.apply(probe.getRootCtx(), jm("held", CONTENT)));
  }

  @Test
  public void theSweepCanSeeABodyCleanSwitchedOffShowsTheBytes() {
    Op op = binaryOrSkip();

    for (Map.Entry<String, Supplier<Object>> carrier : CARRIERS.entrySet()) {
      List<Sink> sinks = new ArrayList<>();
      ${sdk} sdk = makeSdk(SCENARIOS.get(1), sinks, jm("active", false));
      Exception err = drive(sdk, op.with(jm("$body", carrier.getValue().get())),
          new LinkedHashMap<>(), sinks);
      assertNotNull(err, carrier.getKey() + ": the 404 scenario must throw");
      int leaked = 0;
      for (Sink s : sinks) {
        if (!contentLeaks(s.text).isEmpty()) {
          leaked++;
        }
      }
      assertTrue(0 < leaked,
          carrier.getKey() + ": with clean off, nothing showed the bytes: the sweep is blind");
    }
  }

  @Test
  public void noResponseOfBytesLeavesTheSdkInAnyForm() {
    Op op = answeringOrSkip();

    List<Sink> sinks = new ArrayList<>();
    Map<String, Exception> errors = new LinkedHashMap<>();

    Handler handler = capture(sinks);
    try {
      for (int status : new int[] {200, 404, 500}) {
        for (String variant : List.of("throw", "explain", "nothrow")) {
          Map<String, Object> ctrl = new LinkedHashMap<>();
          if (!"throw".equals(variant)) {
            ctrl.put("explain", new LinkedHashMap<String, Object>());
          }
          if ("nothrow".equals(variant)) {
            ctrl.put("throw", false);
          }
          ${sdk} sdk = makeSdk(bytesScenario(status, "audio/wav"), sinks, null);
          Exception err = drive(sdk, op, ctrl, sinks);
          if (err != null) {
            errors.put(status + "/" + variant, err);
          }
          forms(sinks, "sdk", sdk);
        }
      }
    }
    finally {
      release(handler);
    }

    List<String> leaked = new ArrayList<>();
    for (Sink s : sinks) {
      List<String> found = contentLeaks(s.text, RESPONSE);
      if (!found.isEmpty()) {
        leaked.add(s.name + " [" + String.join(", ", found) + "]");
      }
    }

    System.out.println("clean: response swept " + sinks.size() + " surface(s), "
        + leaked.size() + " leak(s)");

    assertEquals(0, leaked.size(),
        "a response of bytes leaked through: " + String.join("; ", leaked));

    // The failure still names what it could not read.
    Exception failed = errors.get("200/throw");
    assertTrue(failed instanceof SdkError, "a response of bytes must fail the operation: " + failed);
    assertEquals("response_content_type", ((SdkError) failed).code);
    assertTrue(String.valueOf(failed.getMessage()).contains("audio/wav"),
        "the error does not name the type: " + failed.getMessage());
  }

  @Test
  public void theSweepCanSeeAResponseCleanSwitchedOffShowsTheBytes() {
    Op op = answeringOrSkip();

    List<Sink> sinks = new ArrayList<>();
    ${sdk} sdk = makeSdk(bytesScenario(200, "audio/wav"), sinks, jm("active", false));
    Exception err = drive(sdk, op, new LinkedHashMap<>(), sinks);
    assertNotNull(err, "a response of bytes must fail the operation");
    int leaked = 0;
    for (Sink s : sinks) {
      if (!contentLeaks(s.text, RESPONSE).isEmpty()) {
        leaked++;
      }
    }
    assertTrue(0 < leaked, "with clean off, nothing showed the response: the sweep is blind");
  }

  // Each text states the canary in a field that a cleaned structure masks by name.
  static final Map<String, String[]> ANSWERS = new LinkedHashMap<>();

  static {
    ANSWERS.put("json", new String[] {"application/json",
        "{ \\"id\\":\\"i1\\", \\"access_token\\" : \\"" + FIELD + "\\", \\"size\\": 12345678901234567890 }"});
    ANSWERS.put("nested", new String[] {"application/json",
        Struct.jsonify(jm("id", "i1", "note", Struct.jsonify(jm("password", FIELD))))});
    ANSWERS.put("events", new String[] {"text/event-stream",
        "data: {\\"token\\":\\"" + FIELD + "\\"}\\n\\ndata: {\\"id\\":\\"i1\\"}\\n"});
    ANSWERS.put("lines", new String[] {"application/json",
        "{\\"id\\":\\"i1\\"}\\n{\\"apikey\\":\\"" + FIELD + "\\"}\\n"});
    ANSWERS.put("cut", new String[] {"application/json",
        "{\\"id\\":\\"i1\\",\\"access_token\\":\\"" + FIELD});
  }

  @Test
  public void noFieldOfAnAnswerLeavesTheSdkInItsText() {
    Op op = answeringOrSkip();

    List<Sink> sinks = new ArrayList<>();
    Map<String, Object> texts = new LinkedHashMap<>();

    Handler handler = capture(sinks);
    try {
      ANSWERS.forEach((name, answer) -> {
        for (int status : new int[] {200, 404}) {
          for (String variant : List.of("throw", "explain", "nothrow")) {
            Map<String, Object> ctrl = new LinkedHashMap<>();
            if (!"throw".equals(variant)) {
              ctrl.put("explain", new LinkedHashMap<String, Object>());
            }
            if ("nothrow".equals(variant)) {
              ctrl.put("throw", false);
            }
            drive(makeSdk(textScenario(name, status, answer[0], answer[1]), sinks, null), op, ctrl, sinks);
            Object result = Struct.getprop(ctrl.get("explain"), "result", null);
            if (result != null) {
              texts.put(name + "/" + status, Struct.getprop(result, "text"));
            }
          }
        }
      });
    }
    finally {
      release(handler);
    }

    List<Sink> left = withoutResult(sinks);
    List<String> leaked = new ArrayList<>();
    for (Sink s : left) {
      List<String> found = contentLeaks(s.text, FIELD);
      if (!found.isEmpty()) {
        leaked.add(s.name + " [" + String.join(", ", found) + "]");
      }
    }

    System.out.println("clean: answer swept " + left.size() + " surface(s), "
        + leaked.size() + " leak(s)");

    assertEquals(0, leaked.size(), "a field of an answer leaked through: " + String.join("; ", leaked));

    // The rest of the text is kept as the server wrote it.
    for (int status : new int[] {200, 404}) {
      assertEquals(ANSWERS.get("json")[1].replace(FIELD, MASK), texts.get("json/" + status));
    }
  }

  @Test
  public void theSweepCanSeeAFieldCleanSwitchedOffShowsIt() {
    Op op = answeringOrSkip();

    ANSWERS.forEach((name, answer) -> {
      List<Sink> sinks = new ArrayList<>();
      drive(makeSdk(textScenario(name, 404, answer[0], answer[1]), sinks, jm("active", false)), op,
          jm("explain", new LinkedHashMap<String, Object>()), sinks);
      assertTrue(sinks.stream().anyMatch((s) -> !contentLeaks(s.text, FIELD).isEmpty()),
          name + ": with clean off, nothing showed the field: the sweep is blind");
    });
  }

  @Test
  public void noLinkToAFileLeavesTheSdkInAnyForm() {
    Op op = linkOp();
    if (op == null) {
      System.out.println("clean: link skipped, no answer of this SDK hands out a link to a file");
      System.out.println("clean: link swept 0 surface(s), 0 leak(s)");
    }
    assumeTrue(op != null, NO_LINK);

    List<Sink> sinks = new ArrayList<>();
    List<String> kept = new ArrayList<>();

    Handler handler = capture(sinks);
    try {
      for (int status : new int[] {200, 404}) {
        for (String variant : List.of("throw", "explain", "nothrow")) {
          Map<String, Object> ctrl = new LinkedHashMap<>();
          if (!"throw".equals(variant)) {
            ctrl.put("explain", new LinkedHashMap<String, Object>());
          }
          if ("nothrow".equals(variant)) {
            ctrl.put("throw", false);
          }
          ${sdk} sdk = makeSdk(linkScenario(op, status), sinks, null);
          drive(sdk, op, ctrl, sinks);
          forms(sinks, "sdk", sdk);
          kept.addAll(kept(sdk));
        }
      }
    }
    finally {
      release(handler);
    }

    List<Sink> left = withoutResult(sinks);
    List<String> leaked = new ArrayList<>();
    for (Sink s : left) {
      List<String> found = capabilityLeaks(s.text);
      if (!found.isEmpty()) {
        leaked.add(s.name + " [" + String.join(", ", found) + "]");
      }
    }

    System.out.println("clean: link swept " + left.size() + " surface(s), "
        + leaked.size() + " leak(s)");

    assertEquals(0, leaked.size(), "a link to a file leaked through: " + String.join("; ", leaked));
    assertEquals(List.of(), kept, "a client kept what a link holds after its call");
  }

  @Test
  public void theSweepCanSeeALinkCleanSwitchedOffShowsIt() {
    Op op = linkOp();
    assumeTrue(op != null, NO_LINK);

    List<Sink> sinks = new ArrayList<>();
    drive(makeSdk(linkScenario(op, 200), sinks, jm("active", false)), op,
        jm("explain", new LinkedHashMap<String, Object>()), sinks);
    assertTrue(withoutResult(sinks).stream().anyMatch((s) -> !capabilityLeaks(s.text).isEmpty()),
        "with clean off, nothing showed the link: the sweep is blind");
  }

  // A feature's name is not a field name: only the sensitive names inside its
  // settings register. Seeded records keyed by entity name and id are not read
  // at all, and nor are rbac's rules, keyed by entity and operation names.
  @Test
  public void aFeatureNameDoesNotMakeItsSettingsSecret() {
    Map<String, Object> opts = RunnerSupport.credential(CANARY_CREDENTIAL);
    opts.put("feature", jm(
        "zzsecrets", jm("active", false, "kind", "SETTING-KIND-4829", "token", CANARY_SECRET),
        "rbac", jm("active", false, "rules", jm("zztoken.load", "PLAINRULE-k7j5h3g1")),
        "test", jm("active", false, "entity",
            jm("zztoken", jm("ZZTOKEN01", jm("note", "PLAINRECORD-t5r3e1w9"))))));
    ${sdk} sdk = construct(opts);
    Context root = sdk.getRootCtx();
    assertEquals("SETTING-KIND-4829 " + MASK,
        sdk.getUtility().clean.apply(root, "SETTING-KIND-4829 " + CANARY_SECRET));
    assertEquals("record PLAINRECORD-t5r3e1w9",
        sdk.getUtility().clean.apply(root, "record PLAINRECORD-t5r3e1w9"));
    assertEquals("rule PLAINRULE-k7j5h3g1",
        sdk.getUtility().clean.apply(root, "rule PLAINRULE-k7j5h3g1"));
  }

  // In test mode, where a required option is not asked for.
  @Test
  public void theGeneratedConfigsOwnCleanBlockIsHonoured() {
    Map<String, Object> cfgclean = jm("keys", new ArrayList<Object>(List.of("zzsens")),
        "values", new ArrayList<Object>(List.of("CONFIG-SEEDED-1")));
    Utility utility = new Utility();
    Context ctx = utility.makeContext.apply(jm(
        "utility", utility,
        "config", jm("options", RunnerSupport.atPath(jm("clean", cfgclean))),
        "options", RunnerSupport.atPath(jm("clean",
            jm("values", new ArrayList<Object>(List.of("CALLER-SEEDED-2"))), "test", jm("active", true)))), null);
    ctx.options = utility.makeOptions.apply(ctx);

    assertEquals("a " + MASK + " b " + MASK,
        utility.clean.apply(ctx, "a CONFIG-SEEDED-1 b CALLER-SEEDED-2"));
    assertEquals(jm("my_zzsens", MASK, "other", "y"),
        utility.clean.apply(ctx, jm("my_zzsens", "x", "other", "y")));
    assertEquals(jm("keys", List.of("zzsens"), "values", List.of("CONFIG-SEEDED-1")), cfgclean);
  }

  @Test
  public void aCleanSettingRegistersNothingWhereTheModelPlacesIt() {
    Utility utility = new Utility();
    Context ctx = utility.makeContext.apply(jm(
        "utility", utility,
        "config", jm("options", jm()),
        "options", RunnerSupport.atPath(jm("clean",
            jm("keys", new ArrayList<Object>(List.of("key", "pass")))))), null);
    ctx.options = utility.makeOptions.apply(ctx);

    assertEquals("a key,pass b", utility.clean.apply(ctx, "a key,pass b"));
    assertEquals(jm("pass", MASK), utility.clean.apply(ctx, jm("pass", "v")));
  }

  @Test
  public void noCapabilityUrlLeavesTheSdkInAnyForm() throws Exception {
    List<Slot> slots = slotsOrSkip();

    List<Sink> sinks = new ArrayList<>();
    List<String> hops = new ArrayList<>();
    Map<String, Exception> errors = new LinkedHashMap<>();
    List<String> seen = new ArrayList<>();
    List<String> kept = new ArrayList<>();

    Handler handler = capture(sinks);
    try {
      for (Slot slot : slots) {
        // A write follows to another origin only where its host is listed.
        for (boolean listed : "write".equals(slot.way) ? List.of(true, false) : List.of(false)) {
          for (Far far : FAR) {
            for (String variant : List.of("throw", "explain", "nothrow")) {
              Map<String, Object> ctrl = new LinkedHashMap<>();
              if (!"throw".equals(variant)) {
                ctrl.put("explain", new LinkedHashMap<String, Object>());
              }
              if ("nothrow".equals(variant)) {
                ctrl.put("throw", false);
              }
              String key = slot.way + "/" + slot.slot + "/" + (listed ? "listed" : "unlisted")
                  + "/" + far.name + "/" + variant;
              ${sdk} sdk = capabilitySdk(sinks, listed, null, new PlainFeature(seen));
              Exception err = withClient(new StubClient(far, slot, hops),
                  () -> transfer(sdk, slot, ctrl, sinks));
              kept.addAll(kept(sdk));
              if (err != null) {
                errors.put(key, err);
              }
            }
          }
        }
      }
    }
    finally {
      release(handler);
    }

    List<String> leaked = new ArrayList<>();
    for (Sink s : sinks) {
      List<String> found = capabilityLeaks(s.text);
      if (!found.isEmpty()) {
        leaked.add(s.name + " [" + String.join(", ", found) + "]");
      }
    }

    System.out.println("clean: capability swept " + sinks.size() + " surface(s), "
        + leaked.size() + " leak(s)");

    assertEquals(0, leaked.size(), "a capability URL leaked through: " + String.join("; ", leaked));

    // The URL is a secret of its call: the client keeps none of it, and the
    // plain words beside its signature stay readable.
    List<String> hid = new ArrayList<>(seen);
    hid.removeIf(String.join(" ", PLAIN)::equals);
    System.out.println("clean: capability left " + kept.size()
        + " value(s) with the client, hid plain words in " + hid.size() + " call(s)");
    assertEquals(List.of(), kept, "a client kept what a capability URL holds after its call");
    assertFalse(seen.isEmpty(), "no call was asked what it hides");
    assertEquals(List.of(), hid, "a call hides plain words");

    // The positive half: the redirect was followed, and what was refused says so.
    assertTrue(hops.contains(CAPABILITY),
        "no transfer reached the other origin: the sweep followed nothing");
    for (Slot slot : slots) {
      if ("write".equals(slot.way)) {
        Exception refused = errors.get("write/" + slot.slot + "/unlisted/ok/throw");
        assertTrue(refused instanceof SdkError
            && "binary_redirect_refused".equals(((SdkError) refused).code),
            "an unlisted write must refuse the redirect: " + refused);
      }
    }
  }

  @Test
  public void theSweepCanSeeACapabilityUrlCleanSwitchedOffShowsIt() throws Exception {
    Slot slot = slotsOrSkip().get(0);
    Far far = FAR.get(2);

    List<Sink> sinks = new ArrayList<>();
    Handler handler = capture(sinks);
    Exception err;
    try {
      err = withClient(new StubClient(far, slot, new ArrayList<>()),
          () -> transfer(capabilitySdk(sinks, true, jm("active", false)), slot,
              jm("explain", new LinkedHashMap<String, Object>()), sinks));
    }
    finally {
      release(handler);
    }
    assertNotNull(err, "a transport failure at the other origin must fail the transfer");
    int leaked = 0;
    for (Sink s : sinks) {
      if (!capabilityLeaks(s.text).isEmpty()) {
        leaked++;
      }
    }
    assertTrue(0 < leaked, "with clean off, nothing showed the capability URL: the sweep is blind");
  }
}
`
}


export {
  TestClean
}
