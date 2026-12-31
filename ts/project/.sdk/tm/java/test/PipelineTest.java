package JAVAPACKAGE.sdktest;

// Direct unit tests for the operation-pipeline utilities. The generated
// entity tests exercise the happy path; these drive the error and edge
// branches (missing spec/response/result, 4xx handling, transport
// failures, feature add semantics, auth header shaping) that a normal
// success-path op never reaches. All utilities are reached through the
// client utility, so this suite is API-agnostic. Mirrors
// tm/go/test/pipeline_test.go.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import static JAVAPACKAGE.sdktest.FeatureHarness.FhLetGo;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhErrCode;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhHasFeature;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhHeld;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhMap;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhResponse;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.StringReader;
import java.io.UncheckedIOException;
import java.lang.management.ManagementFactory;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.math.BigDecimal;
import java.math.BigInteger;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URLEncoder;
import java.net.http.HttpHeaders;
import java.net.http.HttpRequest;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Instant;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.Year;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.OptionalInt;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.locks.LockSupport;
import java.util.function.BiConsumer;
import java.util.function.BiFunction;
import java.util.function.Function;
import java.util.function.IntConsumer;
import java.util.function.Supplier;
import java.util.function.ToLongFunction;
import java.util.regex.Pattern;
import java.util.zip.DeflaterOutputStream;
import java.util.zip.GZIPOutputStream;

import com.sun.net.httpserver.HttpHandler;
import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.BaseFeature;
import JAVAPACKAGE.utility.Binary;
import JAVAPACKAGE.utility.Json;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
public class PipelineTest {

  // plClient builds a client + isolated utility for pipeline utility tests.
  static ProjectNameSDK plClient(Map<String, Object> sdkopts) {
    return ProjectNameSDK.testSDK(null, RunnerSupport.atPath(sdkopts));
  }

  static Context plCtx(ProjectNameSDK client, Utility utility, Map<String, Object> ctrl) {
    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("opname", "load");
    ctxmap.put("client", client);
    ctxmap.put("utility", utility);
    if (ctrl != null) {
      ctxmap.put("ctrl", ctrl);
    }
    return utility.makeContext.apply(ctxmap, client.getRootCtx());
  }

  // --- feature order ------------------------------------------------------

  // The options makeOptions resolves, and the context whose table holds the
  // order it derives.
  record Resolved(Map<String, Object> opts, Context ctx) {
  }

  // resolveOpts runs makeOptions over an options.feature value (map or list).
  // The config declares each feature named here, and the server the options
  // name: makeOptions refuses any other.
  static Resolved resolveOpts(Object feature) {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    Map<String, Object> options = new LinkedHashMap<>();
    options.put("feature", feature);
    options = RunnerSupport.atPath(options);
    Map<String, Object> server = new LinkedHashMap<>();
    server.put("name", RunnerSupport.walk(options, RunnerSupport.pathOf("server.name")));
    server.put("url", "https://order.example.test");
    Map<String, Object> cfg = new LinkedHashMap<>();
    cfg.put("options", new LinkedHashMap<>());
    cfg.put("servers", List.of(server));
    Map<String, Object> generated = new LinkedHashMap<>();
    for (String name : List.of("cache", "metrics", "retry", "test")) {
      generated.put(name, new LinkedHashMap<>());
    }
    cfg.put("feature", generated);
    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("client", client);
    ctxmap.put("utility", utility);
    ctxmap.put("options", options);
    ctxmap.put("config", cfg);
    Context ctx = utility.makeContext.apply(ctxmap, client.getRootCtx());
    return new Resolved(utility.makeOptions.apply(ctx), ctx);
  }

  // Of the active ones, as the constructor reads it: an option filled in names
  // its feature too.
  static String featureOrder(Resolved resolved) {
    Object raw = Option.option(resolved.ctx(), Option.DERIVED.featureorder);
    List<String> names = new ArrayList<>();
    if (raw instanceof List) {
      for (Object o : (List<Object>) raw) {
        String name = o instanceof String ? (String) o : "";
        if (Boolean.TRUE.equals(Option.featureOption(resolved.ctx(), name, "active"))) {
          names.add(name);
        }
      }
    }
    return String.join(",", names);
  }

  @Test
  void featureOrderMapIsTestFirst() {
    Map<String, Object> metrics = new LinkedHashMap<>();
    metrics.put("active", true);
    Map<String, Object> test = new LinkedHashMap<>();
    test.put("active", true);
    Map<String, Object> feature = new LinkedHashMap<>();
    feature.put("metrics", metrics);
    feature.put("test", test);
    assertEquals("test,metrics", featureOrder(resolveOpts(feature)));
  }

  @Test
  void featureOrderArrayPreservesExplicitOrder() {
    Map<String, Object> m1 = new LinkedHashMap<>();
    m1.put("name", "metrics");
    m1.put("active", true);
    Map<String, Object> m2 = new LinkedHashMap<>();
    m2.put("name", "test");
    m2.put("active", true);
    List<Object> feature = new ArrayList<>();
    feature.add(m1);
    feature.add(m2);
    Resolved o = resolveOpts(feature);
    assertEquals("metrics,test", featureOrder(o));
    // The list is normalized to a map for merge/init; opts are preserved.
    assertEquals(Boolean.TRUE,
        Struct.getpath(RunnerSupport.atHome(o.opts()), List.of("feature", "metrics", "active")));
    assertEquals(Boolean.TRUE,
        Struct.getpath(RunnerSupport.atHome(o.opts()), List.of("feature", "test", "active")));
  }

  @Test
  void featureOrderMapNoTestIsSorted() {
    Map<String, Object> retry = new LinkedHashMap<>();
    retry.put("active", true);
    Map<String, Object> cache = new LinkedHashMap<>();
    cache.put("active", true);
    Map<String, Object> feature = new LinkedHashMap<>();
    feature.put("retry", retry);
    feature.put("cache", cache);
    assertEquals("cache,retry", featureOrder(resolveOpts(feature)));
  }

  // plEntity is a minimal fake entity for the list-wrap test.
  static final class PlEntity implements Entity {
    final String name;
    final List<Object> made;

    PlEntity(String name, List<Object> made) {
      this.name = name;
      this.made = made;
    }

    @Override
    public String getName() {
      return name;
    }

    @Override
    public Entity make() {
      return new PlEntity(name, made);
    }

    @Override
    public Object data(Object... args) {
      if (args.length > 0 && args[0] != null) {
        made.add(args[0]);
      }
      return made.isEmpty() ? null : made.get(made.size() - 1);
    }

    @Override
    public Object match(Object... args) {
      return null;
    }
  }

  static String errCodeOf(Runnable r) {
    try {
      r.run();
      return null;
    }
    catch (SdkError e) {
      return e.code;
    }
  }

  static Map<String, Object> stepSpecMap() {
    Map<String, Object> m = new LinkedHashMap<>();
    m.put("step", "s");
    return m;
  }

  // --- makeResponse ---------------------------------------------------------

  @Test
  public void makeResponse_guardsMissingSpecResponseResult() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    Context ctx = plCtx(client, utility, null);
    ctx.spec = null;
    ctx.response = new Response(new LinkedHashMap<>());
    ctx.result = new Result(new LinkedHashMap<>());
    final Context c1 = ctx;
    assertEquals("response_no_spec", errCodeOf(() -> utility.makeResponse.apply(c1)));

    ctx = plCtx(client, utility, null);
    ctx.spec = new Spec(stepSpecMap());
    ctx.response = null;
    ctx.result = new Result(new LinkedHashMap<>());
    final Context c2 = ctx;
    assertEquals("response_no_response", errCodeOf(() -> utility.makeResponse.apply(c2)));

    ctx = plCtx(client, utility, null);
    ctx.spec = new Spec(stepSpecMap());
    ctx.response = new Response(new LinkedHashMap<>());
    ctx.result = null;
    final Context c3 = ctx;
    assertEquals("response_no_result", errCodeOf(() -> utility.makeResponse.apply(c3)));
  }

  @Test
  public void makeResponse_4xxSetsResultErrAndCopiesHeaders() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    Context ctx = plCtx(client, utility, null);
    ctx.spec = new Spec(stepSpecMap());
    ctx.response = new Response(fhResponse(404, null, fhMap("x-a", "1")));
    ctx.result = new Result(new LinkedHashMap<>());
    utility.makeResponse.apply(ctx);
    assertNotNull(ctx.result.err, "expected result.err set on 4xx");
    assertEquals(404, ctx.result.status);
    assertEquals("1", ctx.result.headers.get("x-a"));
  }

  @Test
  public void makeResponse_2xxParsesBodyAndMarksOk() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    Context ctx = plCtx(client, utility, null);
    ctx.spec = new Spec(stepSpecMap());
    ctx.response = new Response(fhResponse(200, fhMap("v", 1), null));
    ctx.result = new Result(new LinkedHashMap<>());
    utility.makeResponse.apply(ctx);
    assertTrue(ctx.result.ok, "expected ok result");
    Map<String, Object> body = (Map<String, Object>) ctx.result.body;
    assertNotNull(body, "expected parsed body");
    assertEquals(1, body.get("v"));
  }

  // A failed call's answer that offers no json(): no step reads its body.
  @Test
  public void makeResponse_anUnreadAnswerToAFailedCallIsLetGoOnce() {
    Map<String, Integer> shapes = new LinkedHashMap<>();
    for (String shape : List.of("its own error", "a failed status", "read by its json")) {
      ProjectNameSDK client = plClient(null);
      Utility utility = client.getUtility();
      Context ctx = plCtx(client, utility, null);
      FhLetGo body = new FhLetGo();
      Map<String, Object> answer = fhHeld("its own error".equals(shape) ? 200 : 503, body);
      if (!"read by its json".equals(shape)) {
        answer.remove("json");
      }
      if ("its own error".equals(shape)) {
        answer.put("err", ctx.makeError("own", "own"));
      }
      utility.fetcher = (c, url, fetchdef) -> answer;
      ctx.spec = reqSpec();
      ctx.point = fhMap("response", fhMap("kind", "its own error".equals(shape) ? "raw" : "json"));
      utility.makeRequest.apply(ctx);
      utility.makeResponse.apply(ctx);
      assertNotNull(ctx.result.err, shape + ": the call did not fail");
      shapes.put(shape, body.count());
    }
    assertEquals(Map.of("its own error", 1, "a failed status", 1, "read by its json", 0), shapes,
        "the answers were let go " + shapes + " time(s)");
  }

  @Test
  public void makeResponse_recordsToCtrlExplain() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    Context ctx = plCtx(client, utility, fhMap("explain", new LinkedHashMap<>()));
    ctx.spec = new Spec(stepSpecMap());
    ctx.response = new Response(fhResponse(200, fhMap("v", 2), null));
    ctx.result = new Result(new LinkedHashMap<>());
    utility.makeResponse.apply(ctx);
    assertNotNull(ctx.ctrl.explain.get("result"), "expected explain.result recorded");
  }

  // --- makeResult -----------------------------------------------------------

  @Test
  public void makeResult_guardsMissingSpecResult() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    Context ctx = plCtx(client, utility, null);
    ctx.spec = null;
    ctx.result = new Result(new LinkedHashMap<>());
    final Context c1 = ctx;
    assertEquals("result_no_spec", errCodeOf(() -> utility.makeResult.apply(c1)));

    ctx = plCtx(client, utility, null);
    ctx.spec = new Spec(stepSpecMap());
    ctx.result = null;
    final Context c2 = ctx;
    assertEquals("result_no_result", errCodeOf(() -> utility.makeResult.apply(c2)));
  }

  @Test
  public void makeResult_listOpWrapsResdataIntoEntities() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    List<Object> made = new ArrayList<>();
    Context ctx = plCtx(client, utility, null);
    Map<String, Object> opdef = new LinkedHashMap<>();
    opdef.put("entity", "x");
    opdef.put("name", "list");
    ctx.op = new JAVAPACKAGE.core.Operation(opdef);
    ctx.entity = new PlEntity("x", made);
    ctx.spec = new Spec(stepSpecMap());
    Map<String, Object> resmap = new LinkedHashMap<>();
    List<Object> resdata = new ArrayList<>();
    resdata.add(fhMap("a", 1));
    resdata.add(fhMap("a", 2));
    resmap.put("resdata", resdata);
    ctx.result = new Result(resmap);

    Result result = utility.makeResult.apply(ctx);
    List<Object> wrapped = (List<Object>) result.resdata;
    assertEquals(2, wrapped.size(), "expected 2 wrapped entities");
    assertEquals(2, made.size(), "expected 2 data() calls");
  }

  @Test
  public void makeResult_emptyListYieldsEmptyResdata() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    List<Object> made = new ArrayList<>();
    Context ctx = plCtx(client, utility, null);
    Map<String, Object> opdef = new LinkedHashMap<>();
    opdef.put("entity", "x");
    opdef.put("name", "list");
    ctx.op = new JAVAPACKAGE.core.Operation(opdef);
    ctx.entity = new PlEntity("x", made);
    ctx.spec = new Spec(stepSpecMap());
    Map<String, Object> resmap = new LinkedHashMap<>();
    resmap.put("resdata", new ArrayList<>());
    ctx.result = new Result(resmap);

    Result result = utility.makeResult.apply(ctx);
    assertTrue(result.resdata instanceof List, "expected list resdata");
    assertEquals(0, ((List<Object>) result.resdata).size());
  }

  // --- listed records -------------------------------------------------------

  static Entity plAnEntity(ProjectNameSDK client) {
    List<Entity> all = plEntities(client);
    return all.isEmpty() ? null : all.get(0);
  }

  // The entities the client makes, whatever this API names them.
  static List<Entity> plEntities(ProjectNameSDK client) {
    return plEntities(client, null);
  }

  static List<Entity> plEntities(ProjectNameSDK client, Map<String, Object> arg) {
    List<Entity> out = new ArrayList<>();
    Method[] accessors = ProjectNameSDK.class.getMethods();
    Arrays.sort(accessors, Comparator.comparing(Method::getName));
    for (Method accessor : accessors) {
      Class<?>[] args = accessor.getParameterTypes();
      if (Modifier.isStatic(accessor.getModifiers()) || 1 != args.length || Map.class != args[0]
          || !Entity.class.isAssignableFrom(accessor.getReturnType())) {
        continue;
      }
      try {
        if (accessor.invoke(client, new Object[] { arg }) instanceof Entity ent) {
          out.add(ent);
        }
      }
      catch (ReflectiveOperationException e) {
        throw new RuntimeException(e);
      }
    }
    return out;
  }

  // A hook that records each name it fires, in front of the utility's own.
  static List<String> plRecording(Utility utility) {
    List<String> fired = new ArrayList<>();
    Utility.HookFn hook = utility.featureHook;
    utility.featureHook = (ctx, name) -> {
      fired.add(name);
      hook.apply(ctx, name);
    };
    return fired;
  }

  // These records as a list operation's result, shaped by makeResult.
  static List<Object> plListed(ProjectNameSDK client, Entity ent, List<Object> records) {
    Utility utility = client.getRootCtx().utility;
    Context ctx = utility.makeContext.apply(fhMap("opname", "list", "entity", ent),
        client.getRootCtx());
    ctx.spec = new Spec(stepSpecMap());
    ctx.result = new Result(fhMap("resdata", records));
    Object listed = utility.makeResult.apply(ctx).resdata;
    return listed instanceof List ? (List<Object>) listed : new ArrayList<>();
  }

  // What an entity holds in a field of its own.
  static Object plHeld(Object ent, String name) {
    for (Class<?> c = ent.getClass(); null != c; c = c.getSuperclass()) {
      try {
        Field held = c.getDeclaredField(name);
        held.setAccessible(true);
        return held.get(ent);
      }
      catch (NoSuchFieldException e) {
        // Declared further up.
      }
      catch (IllegalAccessException e) {
        throw new RuntimeException(e);
      }
    }
    return fail(ent.getClass().getName() + " holds no " + name);
  }

  static List<Object> plItems() {
    return new ArrayList<>(List.of(fhMap("id", "item0"), fhMap("id", "item1"), fhMap("id", "item2")));
  }

  @Test
  public void listedRecordIsOneEntityOnTheClientUtilityWithEachHookOnce() {
    ProjectNameSDK client = ProjectNameSDK.testSDK(null, null);
    Entity ent = plAnEntity(client);
    Assumptions.assumeTrue(null != ent, "this SDK has no entity");
    Utility utility = client.getRootCtx().utility;
    List<String> fired = plRecording(utility);
    List<Object> listed = plListed(client, ent, plItems());
    List<Integer> counts = new ArrayList<>();
    for (String name : List.of("PostConstructEntity", "SetData", "GetData")) {
      counts.add(Collections.frequency(fired, name));
    }
    assertEquals(List.of(3, 3, 3), counts,
        "PostConstructEntity, SetData and GetData fired " + counts + " times for 3 records");
    assertEquals(3, listed.size());
    for (int i = 0; i < listed.size(); i++) {
      assertTrue(utility == plHeld(listed.get(i), "utility"),
          "listed record " + i + " holds a utility of its own, not the client's");
      assertEquals(Struct.jsonify(plItems().get(i)), Struct.jsonify(((Entity) listed.get(i)).data()));
    }
  }

  @Test
  public void entitySeesAUtilityMemberTheClientSetsAfterTheEntityWasMade() {
    ProjectNameSDK client = ProjectNameSDK.testSDK(null, null);
    Entity ent = plAnEntity(client);
    Assumptions.assumeTrue(null != ent, "this SDK has no entity");
    List<String> fired = plRecording(client.getRootCtx().utility);
    ent.data(fhMap("id", "item0"));
    assertEquals(List.of("SetData", "GetData"), fired,
        "expected SetData and GetData through the client's hook, got " + fired);
  }

  // Counted against a base lacking one of the two, in rounds that alternate,
  // so that only what differs between the bases is compared, however far
  // the JIT has compiled the context.
  @Test
  public void contextMakesNoControlOrMetaItTakesFromItsBase() {
    Assumptions.assumeTrue(ManagementFactory.getThreadMXBean() instanceof com.sun.management.ThreadMXBean,
        "this JVM counts no allocation per thread");
    com.sun.management.ThreadMXBean counter =
        (com.sun.management.ThreadMXBean) ManagementFactory.getThreadMXBean();
    Assumptions.assumeTrue(counter.isThreadAllocatedMemoryEnabled(),
        "this JVM counts no allocation per thread");
    ProjectNameSDK client = ProjectNameSDK.testSDK(null, null);
    Entity ent = plAnEntity(client);
    Assumptions.assumeTrue(null != ent, "this SDK has no entity");
    Utility utility = client.getRootCtx().utility;
    Map<String, Object> ctxmap = fhMap("entity", ent);
    ToLongFunction<Context> made = (base) -> {
      long before = counter.getCurrentThreadAllocatedBytes();
      for (int i = 0; i < 100; i++) {
        utility.makeContext.apply(ctxmap, base);
      }
      return counter.getCurrentThreadAllocatedBytes() - before;
    };
    Context base = utility.makeContext.apply(new LinkedHashMap<>(), client.getRootCtx());
    Context noctrl = utility.makeContext.apply(new LinkedHashMap<>(), client.getRootCtx());
    noctrl.ctrl = null;
    Context nometa = utility.makeContext.apply(new LinkedHashMap<>(), client.getRootCtx());
    nometa.meta = null;
    long taken = Long.MAX_VALUE;
    long ctrl = Long.MAX_VALUE;
    long meta = Long.MAX_VALUE;
    for (int round = 0; round < 5; round++) {
      taken = Math.min(taken, made.applyAsLong(base));
      ctrl = Math.min(ctrl, made.applyAsLong(noctrl));
      meta = Math.min(meta, made.applyAsLong(nometa));
    }
    assertTrue(taken < ctrl && taken < meta, "a context taking its base's control and meta allocated "
        + taken + " bytes, one making its control " + ctrl + ", one making its meta " + meta);
  }

  // --- makeRequest ----------------------------------------------------------

  static Spec reqSpec() {
    Map<String, Object> m = new LinkedHashMap<>();
    m.put("base", "http://h");
    m.put("path", "a");
    m.put("method", "GET");
    m.put("headers", new LinkedHashMap<>());
    m.put("step", "s");
    return new Spec(m);
  }

  @Test
  public void makeRequest_guardsMissingSpec() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    utility.fetcher = (ctx, url, fetchdef) -> fhResponse(200, null, null);

    Context ctx = plCtx(client, utility, null);
    ctx.spec = null;
    assertEquals("request_no_spec", errCodeOf(() -> utility.makeRequest.apply(ctx)));
  }

  @Test
  public void makeRequest_transportErrorCarriedOnResponse() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    utility.fetcher = (ctx, url, fetchdef) -> {
      throw ctx.makeError("boom", "boom");
    };

    Context ctx = plCtx(client, utility, null);
    ctx.spec = reqSpec();
    Response resp = utility.makeRequest.apply(ctx);
    assertNotNull(resp.err, "expected transport error carried");
    assertEquals("boom", fhErrCode(resp.err));
  }

  @Test
  public void makeRequest_nilTransportResultBecomesResponseError() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    utility.fetcher = (ctx, url, fetchdef) -> null;

    Context ctx = plCtx(client, utility, null);
    ctx.spec = reqSpec();
    Response resp = utility.makeRequest.apply(ctx);
    assertNotNull(resp.err, "expected response error for nil transport result");
  }

  @Test
  public void makeRequest_normalTransportResponseWrapped() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    utility.fetcher = (ctx, url, fetchdef) -> fhResponse(200, fhMap("a", 1), null);

    Context ctx = plCtx(client, utility, null);
    ctx.spec = reqSpec();
    Response resp = utility.makeRequest.apply(ctx);
    assertEquals(200, resp.status);
  }

  @Test
  public void makeRequest_recordsFetchdefToCtrlExplain() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    utility.fetcher = (ctx, url, fetchdef) -> fhResponse(200, null, null);

    Context ctx = plCtx(client, utility, fhMap("explain", new LinkedHashMap<>()));
    ctx.spec = reqSpec();
    utility.makeRequest.apply(ctx);
    assertNotNull(ctx.ctrl.explain.get("fetchdef"), "expected explain.fetchdef recorded");
  }

  // A body direct() does not read is let go once, whether or not it is
  // held as both the answer's stream and its body.
  @Test
  public void direct_anAnswerItDoesNotReadIsLetGoOnce() {
    Map<String, Integer> shapes = new LinkedHashMap<>();
    for (String shape : List.of("no content", "a stream", "held as both")) {
      FhLetGo body = new FhLetGo();
      BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
        Map<String, Object> res = fhHeld("no content".equals(shape) ? 204 : 200, body);
        if (!"no content".equals(shape)) {
          res.remove("json");
          res.put("headers", fhMap("content-type", "application/octet-stream"));
        }
        if ("held as both".equals(shape)) {
          res.put("stream", body);
        }
        return res;
      };
      // A cache would read the answer itself.
      Map<String, Object> res = new ProjectNameSDK(RunnerSupport.atPath(fhMap(
          "auth", fhMap("active", false), "base", "http://direct.test/api",
          "allow", fhMap("op", List.of("direct")), "feature", fhMap("cache", fhMap("active", false)),
          "system", fhMap("fetch", fetch)))).direct(fhMap("path", "/thing"));
      assertEquals(true, res.get("ok"), shape + ": " + res);
      shapes.put(shape, body.count());
    }
    assertEquals(Map.of("no content", 1, "a stream", 1, "held as both", 1), shapes,
        "the answers were let go " + shapes + " time(s)");
  }

  // A transport of a program's own may state neither headers nor a status text.
  @Test
  public void direct_anAnswerWithoutHeadersOrAStatusText() {
    Supplier<Object> cut = () -> {
      throw new RuntimeException("cut");
    };
    Supplier<Object> whole = () -> fhMap("id", "a");
    for (int status : List.of(200, 503)) {
      BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) ->
          fhMap("status", status, "json", 200 == status ? whole : cut);
      Map<String, Object> res = new ProjectNameSDK(RunnerSupport.atPath(fhMap(
          "auth", fhMap("active", false), "base", "http://direct.test/api",
          "allow", fhMap("op", List.of("direct")), "feature", fhMap("retry", fhMap("active", false)),
          "system", fhMap("fetch", fetch)))).direct(fhMap("path", "/thing"));
      assertEquals(200 == status, res.get("ok"), status + ": " + res);
      assertTrue(res.containsKey("headers") && null == res.get("headers"), status + ": " + res);
      assertFalse(String.valueOf(res.get("err")).contains("java.lang.Object"), status + ": " + res);
    }
  }

  // The point is what the generated config holds for an update whose definition
  // declares no body.
  static Spec undeclaredBodySpec(Map<String, Object> data, Map<String, Object> call) {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    ctx.op = new JAVAPACKAGE.core.Operation(fhMap("name", "update", "input", "data"));
    ctx.point = fhMap("method", "PUT", "parts", List.of("thing", "{id}", "seen"),
        "params", List.of("id"),
        "args", fhMap(
            "params", List.of(fhMap("name", "id", "orig", "id", "kind", "param")),
            "header", List.of(fhMap("name", "trace", "orig", "X-Trace", "kind", "header")),
            "query", List.of(fhMap("name", "full", "orig", "full", "kind", "query")),
            "path", List.of(fhMap("name", "id"))),
        "transform", fhMap("req", "`reqdata`", "res", "`body`"),
        "body", fhMap("kind", "none"));
    ctx.reqdata = data;
    ctx.ctrl.headers = call;
    ctx.spec = new Spec(fhMap("base", "http://h", "path", "a", "method", "PUT", "headers", ownHeaders(call)));
    ctx.spec.params = utility.prepareParams.apply(ctx);
    ctx.spec.body = utility.prepareBody.apply(ctx);
    utility.makeFetchDef.apply(ctx);
    return ctx.spec;
  }

  // The call's own headers, or else the client's.
  static Map<String, Object> ownHeaders(Map<String, Object> call) {
    return call == null ? fhMap("content-type", "application/json") : new LinkedHashMap<>(call);
  }

  static Object sentHeaders(String method, Object body, Map<String, Object> call) {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    ctx.ctrl.headers = call;
    ctx.spec = reqSpec();
    ctx.spec.method = method;
    ctx.spec.body = body;
    ctx.spec.headers = ownHeaders(call);
    return utility.makeFetchDef.apply(ctx).get("headers");
  }

  @Test
  public void makeFetchDef_writeOrDeleteWithoutABodyStatesNoContentType() {
    for (String method : List.of("POST", "PUT", "PATCH", "DELETE")) {
      assertEquals(fhMap(), sentHeaders(method, null, null), method);
    }
  }

  @Test
  public void makeFetchDef_deleteWithoutABodyKeepsTheContentTypeItsCallPasses() {
    Map<String, Object> own = fhMap("Content-Type", "text/plain");
    assertEquals(own, sentHeaders("DELETE", null, own));
  }

  @Test
  public void makeFetchDef_deleteWithABodyKeepsThatOfTheClientAsAGetOrAHeadDoesWithoutOne() {
    assertEquals(ownHeaders(null), sentHeaders("DELETE", fhMap("x", 1), null));
    assertEquals(ownHeaders(null), sentHeaders("GET", null, null));
    assertEquals(ownHeaders(null), sentHeaders("HEAD", null, null));
  }

  @Test
  public void prepareBody_undeclaredSendsTheArgumentsWithoutOne() {
    Spec spec = undeclaredBodySpec(fhMap("id", "t1", "trace", "a1", "full", true), null);
    assertEquals(null, spec.body);
    assertEquals(fhMap(), spec.headers);
    assertEquals(fhMap("id", "t1"), spec.params);
  }

  @Test
  public void prepareBody_withoutOneTheContentTypeACallPassesItselfStays() {
    Spec spec = undeclaredBodySpec(fhMap("id", "t1"), fhMap("Content-Type", "text/plain"));
    assertEquals(null, spec.body);
    assertEquals(fhMap("Content-Type", "text/plain"), spec.headers);
  }

  @Test
  public void prepareBody_undeclaredIsSentForANameBeyondTheArguments() {
    Spec spec = undeclaredBodySpec(fhMap("id", "t1", "trace", "a1", "note", "n"), null);
    assertEquals(fhMap("note", "n"), spec.body);
    assertEquals(fhMap("content-type", "application/json"), spec.headers);
  }

  // With no origin in the base, a path that starts with // names a host.
  @Test
  public void makeUrl_followedLinkIsSentAsWrittenAndNamesNoHost() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    for (String[] c : new String[][] {
        {"http://h", "/v1//a", "http://h/v1//a"},
        {"http://h", "//other.test/a", "http://h//other.test/a"},
        {"", "//other.test/a", "/other.test/a"}}) {
      Context ctx = plCtx(client, utility, null);
      ctx.spec = new Spec(fhMap("base", c[0], "path", c[1]));
      ctx.spec.followed = true;
      ctx.result = new Result(new LinkedHashMap<>());
      assertEquals(c[2], utility.makeUrl.apply(ctx));
    }
  }

  @Test
  public void makeUrl_theParametersFollowTheQueryAPathHolds() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    java.util.function.BiFunction<String, Map<String, Object>, String> asked = (path, query) -> {
      Context ctx = plCtx(client, utility, null);
      ctx.spec = new Spec(fhMap("base", "http://h", "path", path, "params", fhMap("id", "u1"), "query", query));
      ctx.spec.authquery.add("api_key");
      ctx.result = new Result(new LinkedHashMap<>());
      String url = utility.makeUrl.apply(ctx);
      assertFalse(ctx.result.resmatch.containsKey("api_key"));
      return url;
    };
    assertEquals("http://h/x?page=2", asked.apply("/x?page=2", fhMap()));
    assertEquals("http://h/x?page=2&size=5", asked.apply("/x?page=2", fhMap("size", 5)));
    assertEquals("http://h/x?page=2&api_key=KEY01", asked.apply("/x?page=2", fhMap("api_key", "KEY01")));
    assertEquals("http://h/x?page=2&size=5#top", asked.apply("/x?page=2#top", fhMap("size", 5)));
    assertEquals("http://h/x?size=5", asked.apply("/x?", fhMap("size", 5)));
    assertEquals("http://h/x/?next=https://a/b", asked.apply("/x/?next=https://a/b", fhMap()));
    assertEquals("http://h/x/u1?user=u1", asked.apply("/x/{id}?user={id}", fhMap()));
    assertEquals("url_param_missing", errCodeOf(() -> asked.apply("/x?user={name}", fhMap())));
  }

  @Test
  public void done_cleanedExplainKeepsTheBodySizeNeverASensitiveField() {
    String field = "CANARY-PW-j4k8m2n6p0";
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    Object[] sent = new Object[1];
    utility.fetcher = (ctx, url, fetchdef) -> {
      sent[0] = fetchdef.get("body");
      return fhResponse(200, null, null);
    };

    Context ctx = plCtx(client, utility, fhMap("explain", new LinkedHashMap<>()));
    ctx.spec = reqSpec();
    ctx.spec.method = "POST";
    ctx.spec.body = fhMap("password", field, "title", "t");
    utility.makeRequest.apply(ctx);
    ctx.ctrl.explain.put("spec", ctx.spec);
    ctx.result.ok = true;
    utility.done.apply(ctx);
    assertTrue(sent[0] instanceof String && ((String) sent[0]).contains(field),
        "the transport was not handed the field: " + sent[0]);
    assertFalse(String.valueOf(ctx.ctrl.explain).contains(field),
        "the explain record carries the field: " + ctx.ctrl.explain);
    Map<?, ?> fetchdef = (Map<?, ?>) ctx.ctrl.explain.get("fetchdef");
    assertFalse(fetchdef.containsKey("body"), "the explain record keeps the body");
    assertEquals(((String) sent[0]).length(), fetchdef.get("bodySize"));
    assertEquals("POST", fetchdef.get("method"));
  }

  // --- done / makeError -------------------------------------------------------

  @Test
  public void done_returnsResdataOnSuccess() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    Context ctx = plCtx(client, utility, null);
    Map<String, Object> resmap = new LinkedHashMap<>();
    resmap.put("ok", true);
    resmap.put("resdata", fhMap("id", "i1"));
    ctx.result = new Result(resmap);
    Object out = utility.done.apply(ctx);
    Map<String, Object> om = (Map<String, Object>) out;
    assertNotNull(om, "expected resdata");
    assertEquals("i1", om.get("id"));
  }

  @Test
  public void done_errorsWhenNotOk() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    Context ctx = plCtx(client, utility, null);
    Map<String, Object> resmap = new LinkedHashMap<>();
    resmap.put("ok", false);
    ctx.result = new Result(resmap);
    try {
      utility.done.apply(ctx);
      fail("expected an error when result not ok");
    }
    catch (RuntimeException e) {
      // expected
    }
  }

  @Test
  public void makeError_returnsResdataWhenThrowFalse() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    Context ctx = plCtx(client, utility, null);
    ctx.ctrl.throwing = false;
    Map<String, Object> resmap = new LinkedHashMap<>();
    resmap.put("ok", false);
    resmap.put("resdata", "fallback");
    ctx.result = new Result(resmap);
    Object out = utility.makeError.apply(ctx, ctx.makeError("test_code", "test message"));
    assertEquals("fallback", out);
  }

  @Test
  public void makeError_recordsToCtrlExplain() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();

    Context ctx = plCtx(client, utility, fhMap("explain", new LinkedHashMap<>()));
    ctx.ctrl.throwing = false;
    Map<String, Object> resmap = new LinkedHashMap<>();
    resmap.put("ok", false);
    ctx.result = new Result(resmap);
    utility.makeError.apply(ctx, ctx.makeError("x", "x"));
    assertNotNull(ctx.ctrl.explain.get("err"), "expected explain.err recorded");
  }

  // --- featureAdd -------------------------------------------------------------

  @Test
  public void featureAdd_appendsByDefault() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    int start = client.features.size();
    BaseFeature f = new BaseFeature();
    utility.featureAdd.apply(ctx, f);
    assertEquals(start + 1, client.features.size());
    assertEquals(f, client.features.get(client.features.size() - 1),
        "expected the feature appended last");
  }

  @Test
  public void featureAdd_orderingBeforeAfterReplace() {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    client.features = new ArrayList<>();

    utility.featureAdd.apply(ctx, named("a"));
    utility.featureAdd.apply(ctx, named("b"));
    assertEquals("a,b", names(client), "setup");

    BaseFeature before = named("z1");
    before.addOpts = fhMap("__before__", "b");
    utility.featureAdd.apply(ctx, before);
    assertEquals("a,z1,b", names(client), "__before__");

    BaseFeature after = named("z2");
    after.addOpts = fhMap("__after__", "a");
    utility.featureAdd.apply(ctx, after);
    assertEquals("a,z2,z1,b", names(client), "__after__");

    BaseFeature repl = named("z3");
    repl.addOpts = fhMap("__replace__", "z1");
    utility.featureAdd.apply(ctx, repl);
    assertEquals("a,z2,z3,b", names(client), "__replace__");

    // An ordering option naming no existing feature falls back to append.
    BaseFeature miss = named("z4");
    miss.addOpts = fhMap("__before__", "missing");
    utility.featureAdd.apply(ctx, miss);
    assertEquals("a,z2,z3,b,z4", names(client), "fallback append");
  }

  static BaseFeature named(String name) {
    BaseFeature f = new BaseFeature();
    f.name = name;
    return f;
  }

  static String names(ProjectNameSDK client) {
    StringBuilder out = new StringBuilder();
    for (int i = 0; i < client.features.size(); i++) {
      if (i > 0) {
        out.append(",");
      }
      out.append(client.features.get(i).getName());
    }
    return out.toString();
  }

  // --- prepareAuth --------------------------------------------------------------

  // A cookie credential as prepareAuth writes it: `<scheme>=K` for the probe
  // key, with no scheme prefix and nothing else in the bag.
  static final Pattern COOKIE_PAIR = Pattern.compile("^[^=;]+=K$");

  static Spec authSpec() {
    Map<String, Object> m = new LinkedHashMap<>();
    m.put("headers", new LinkedHashMap<String, Object>());
    m.put("query", new LinkedHashMap<String, Object>());
    m.put("step", "s");
    return new Spec(m);
  }

  // Where this SDK's prepareAuth actually puts the credential. The name is
  // the API's OWN scheme name, not always "authorization", so it is
  // discovered rather than asserted. `pair` is the `<scheme>=` lead-in of a
  // COOKIE credential, which rides the header bag under the key "cookie"
  // instead of taking a header of its own.
  record AuthCred(String where, String name, Object value, String pair) {
  }

  // A cookie credential rides the header bag, because a cookie IS a header.
  static Map<String, Object> authBag(Spec spec, String where) {
    return "query".equals(where) ? spec.query : spec.headers;
  }

  // The options auth block every case passes.
  static Map<String, Object> authBlock(String prefix) {
    return fhMap("prefix", prefix);
  }

  // A credential, the first scheme's slots set in order, beside other options.
  static Map<String, Object> authWith(List<Object> values, Map<String, Object> more) {
    Map<String, Object> opts = RunnerSupport.credential(values.toArray());
    opts.putAll(more);
    return opts;
  }

  // Run prepareAuth with both containers present and see which one the
  // generated utility writes to, and under what name. Null means this SDK
  // places no credential at all - a public API - which is a legitimate
  // shape, and the tests below assert exactly that instead.
  static AuthCred authProbe(Map<String, Object> sdkopts) {
    return authFound(plClient(sdkopts));
  }

  // Where a client's own prepareAuth places its credential on a blank spec.
  static AuthCred authFound(ProjectNameSDK client) {
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    ctx.spec = authSpec();
    utility.prepareAuth.apply(ctx);
    for (String where : new String[] { "headers", "query" }) {
      for (Map.Entry<String, Object> entry : authBag(ctx.spec, where).entrySet()) {
        Object value = entry.getValue();
        String pair = "";
        if ("headers".equals(where) && "cookie".equals(entry.getKey())
            && value instanceof String
            && COOKIE_PAIR.matcher((String) value).matches()) {
          String text = (String) value;
          pair = text.substring(0, text.length() - 1);
        }
        return new AuthCred(where, entry.getKey(), value, pair);
      }
    }
    return null;
  }

  // A first set of several schemes places each where the API declares it, and
  // takes no auth.prefix.
  static final boolean SEVERAL = !RunnerSupport.sets().isEmpty()
      && 1 < Option.setSchemes(RunnerSupport.sets().get(0)).size();

  static void authSingle() {
    Assumptions.assumeFalse(SEVERAL,
        "the first set of this SDK sends several schemes, each placed where the API declares it");
  }

  // A client that signs leaves the credential to the hmac feature, so these
  // cases run on the scheme keyed pins, and skip where the API declares none.
  static Map<String, Object> authKeyed(Map<String, Object> sdkopts) {
    Map<String, Object> pinned = RunnerSupport.keyed(sdkopts);
    Assumptions.assumeTrue(null != pinned, RunnerSupport.UNKEYED);
    return pinned;
  }

  static AuthCred authCredential() {
    return authProbe(authKeyed(authWith(List.of("K"), fhMap("auth", authBlock("Bearer")))));
  }

  // Every credential this SDK could place: each slot its scheme binds set, so
  // something lands unless the API is public.
  static AuthCred authAnyCredential() {
    return authProbe(authKeyed(authWith(List.of("K", "S"), fhMap("auth", authBlock("Bearer")))));
  }

  // The scheme the cases run on decides what goes out: a key or a token as it
  // is, HTTP Basic the user and password joined and base64-encoded (RFC 7617).
  static boolean authBasic() {
    Map<String, Object> chosen = RunnerSupport.schemeOf(
        authKeyed(authWith(List.of("K"), fhMap("auth", authBlock("Bearer")))));
    return null != chosen && "basic".equals(chosen.get("kind"));
  }

  // A primary scheme that is static and signs nothing places its credential.
  static boolean authStatic() {
    Object first = Config.sharedConfig().get("schemes");
    return first instanceof List && !((List<Object>) first).isEmpty()
        && RunnerSupport.PLACING.contains(
            Helpers.toMapAny(((List<Object>) first).get(0)).get("kind"));
  }

  static String b64(String text) {
    return java.util.Base64.getEncoder().encodeToString(text.getBytes(StandardCharsets.UTF_8));
  }

  static String authSent(String key) {
    return authBasic() ? b64(key + ":") : key;
  }

  // Runs prepareAuth over a fresh spec, seeding the credential slot first
  // when seed is non-null, and reports what is left there.
  static Object[] authPlaced(Map<String, Object> sdkopts, Object seed) {
    AuthCred cred = authCredential();
    ProjectNameSDK client = plClient(authKeyed(sdkopts));
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    ctx.spec = authSpec();
    if (cred != null && seed != null) {
      // Seed what prepareAuth would have written: cred.pair() is the
      // `<scheme>=` lead-in for a cookie and "" for a header or query, so an
      // opaque seed is never mistaken for a stranger's cookie.
      authBag(ctx.spec, cred.where()).put(cred.name(), cred.pair() + seed);
    }
    utility.prepareAuth.apply(ctx);
    if (cred == null) {
      return new Object[] { null, Boolean.FALSE };
    }
    Map<String, Object> bag = authBag(ctx.spec, cred.where());
    return new Object[] { bag.get(cred.name()), bag.containsKey(cred.name()) };
  }

  // Where no credential is placed, what holds the scheme's name is the caller's and goes out.
  static Object authLeft() {
    AuthCred cred = authCredential();
    return null == cred ? null : cred.pair() + "stale";
  }

  @Test
  public void prepareAuth_guardsMissingSpec() {
    authSingle();
    ProjectNameSDK client = plClient(RunnerSupport.credential("K"));
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    ctx.spec = null;
    assertEquals("auth_no_spec", errCodeOf(() -> utility.prepareAuth.apply(ctx)));
  }

  // Without this the cases below cannot fail for an SDK whose credential the
  // probe misses: every one of them takes the public-API path instead.
  @Test
  public void prepareAuth_probeFindsTheCredentialThisSdkPlaces() {
    authSingle();
    AuthCred cred = authCredential();
    assertEquals(null == cred, null == authAnyCredential(),
        "the probe missed a credential this SDK places, so every case "
        + "takes the public-API path");
    assertFalse(authStatic() && null == cred,
        "the probe found no credential, though the primary scheme places one");
  }

  @Test
  public void prepareAuth_credentialPlacedWhereThisApiPutsIt() {
    authSingle();
    AuthCred cred = authCredential();
    if (cred == null) {
      // A public API places nothing, and that is the whole assertion.
      Object[] got = authPlaced(authWith(List.of("K"), fhMap("auth", authBlock("Bearer"))), null);
      assertFalse((Boolean) got[1], "expected no credential placed at all");
      return;
    }
    assertTrue("headers".equals(cred.where()) || "query".equals(cred.where()),
        "unexpected credential container " + cred.where());
    if (!"".equals(cred.pair())) {
      // A cookie credential is a `<scheme>=<key>` pair, and the scheme name
      // leaves no room for the option's prefix.
      assertTrue(COOKIE_PAIR.matcher(String.valueOf(cred.value())).matches(),
          "expected a cookie pair, got " + cred.value());
      return;
    }
    // A header credential is prefix-joined; a query credential is the raw
    // key, because a query parameter has nowhere to put a scheme name.
    assertEquals("query".equals(cred.where()) ? "K" : "Bearer " + authSent("K"), cred.value());
  }

  @Test
  public void prepareAuth_rawCredentialEmptyPrefixAsIs() {
    authSingle();
    Object[] got = authPlaced(authWith(List.of("K"), fhMap("auth", authBlock(""))), null);
    AuthCred cred = authCredential();
    if (cred == null) {
      assertFalse((Boolean) got[1], "expected no credential placed at all");
      return;
    }
    assertEquals(cred.pair() + authSent("K"), got[0]);
  }

  @Test
  public void prepareAuth_emptyCredentialPlacesNone() {
    authSingle();
    assertEquals(authLeft(),
        authPlaced(authWith(List.of(""), fhMap("auth", authBlock("Bearer"))), "stale")[0]);
  }

  @Test
  public void prepareAuth_authSwitchedOffPlacesNoCredential() {
    authSingle();
    assertEquals(authLeft(),
        authPlaced(authWith(List.of("K"), fhMap("auth", fhMap("active", false))), "stale")[0]);
  }

  @Test
  public void prepareAuth_missingCredentialOptionPlacesNoCredential() {
    authSingle();
    Map<String, Object> sdkopts = fhMap("auth", authBlock("Bearer"));
    Map<String, Object> options = RunnerSupport.atHome(plClient(authKeyed(sdkopts)).options());
    for (String id : RunnerSupport.slotIds(RunnerSupport.schemeOf(null))) {
      Object value = RunnerSupport.walk(options, id);
      Assumptions.assumeFalse(value instanceof String && !"".equals(value),
          "SDK options carry a configured credential; case not reproducible here");
    }
    assertEquals(authLeft(), authPlaced(sdkopts, "stale")[0]);
  }

  // A header's name has no case, the header that holds the cookies included; a
  // cookie's and a query parameter's name has one. A query argument gives way.
  @Test
  public void prepareAuth_credentialReplacesTheCallersAndWhatACallPassesStays() {
    authSingle();
    AuthCred cred = authCredential();
    if (null == cred) {
      return;
    }
    String pair = cred.pair();
    String kind = !pair.isEmpty() ? "cookie" : "query".equals(cred.where()) ? "query" : "header";
    String name = pair.isEmpty() ? cred.name() : pair.substring(0, pair.length() - 1);
    String upper = name.toUpperCase(Locale.ROOT);
    if (upper.equals(name)) {
      upper = name.toLowerCase(Locale.ROOT);
    }
    Map<String, Object> seeded = switch (kind) {
      case "header" -> fhMap("x-other", "1", upper, "stale");
      case "cookie" -> fhMap("Cookie", "other=1; " + upper + "=2; " + name + "=stale");
      default -> fhMap("other", "1", upper, "2", name, "stale");
    };
    Map<String, Object> wanted = switch (kind) {
      case "header" -> fhMap("x-other", "1", name, authSent("K"));
      case "cookie" -> fhMap("cookie", "other=1; " + upper + "=2; " + name + "=K");
      default -> fhMap("other", "1", upper, "2", name, "K");
    };
    for (boolean passed : new boolean[] {false, true}) {
      ProjectNameSDK client = plClient(authKeyed(authWith(List.of("K"), fhMap("auth", authBlock("")))));
      Context ctx = plCtx(client, client.getUtility(), null);
      ctx.spec = authSpec();
      ctx.point = fhMap("args", fhMap(kind, List.of(fhMap("name", "own", "orig", name))));
      ctx.reqmatch = passed ? fhMap("own", "stale") : fhMap();
      authBag(ctx.spec, cred.where()).putAll(seeded);
      client.getUtility().prepareAuth.apply(ctx);
      assertEquals(passed && !"query".equals(kind) ? seeded : wanted, authBag(ctx.spec, cred.where()),
          "passed: " + passed);
    }
  }

  // HTTP Basic joins the user with a password, which may be empty (RFC 7617):
  // Lob documents its key as the user with a blank password.
  @Test
  public void prepareAuth_httpBasicSendsTheUserWithABlankPassword() {
    authSingle();
    AuthCred cred = authCredential();
    assertFalse(authBasic() && null == cred,
        "the probe found no credential where the scheme is HTTP Basic");
    Assumptions.assumeTrue(authBasic() && "headers".equals(cred.where())
        && "".equals(cred.pair()), "the scheme these cases run on is not HTTP Basic in a header");
    Map<String, Object> auth = fhMap("auth", authBlock("Basic"));
    List<Object[]> cases = new ArrayList<>();
    cases.add(new Object[] {List.of("K", "S"), "Basic " + b64("K:S")});
    cases.add(new Object[] {List.of("K"), "Basic " + b64("K:")});
    cases.add(new Object[] {List.of("K", ""), "Basic " + b64("K:")});
    for (Object[] c : cases) {
      assertEquals(c[1], authPlaced(authWith((List<Object>) c[0], auth), null)[0],
          String.valueOf(c[0]));
    }
    assertEquals(authLeft(), authPlaced(authWith(List.of("", "S"), auth), "stale")[0],
        "a blank user should place no credential");
  }

  // --- makePoint: allow.op ---------------------------------------------------

  static Object plPoint(String allow, Map<String, Object> reqmatch,
      List<Object> points) {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    ctx.op = new JAVAPACKAGE.core.Operation(fhMap(
        "name", "load", "entity", "episode", "input", "match", "points", points));
    // Options of its own, read as given: a context with no table.
    ctx.optable = null;
    ctx.options = RunnerSupport.atPath(fhMap("allow", fhMap("op", List.of(allow))));
    ctx.reqmatch = reqmatch;
    ctx.match = new LinkedHashMap<>();
    try {
      return utility.makePoint.apply(ctx);
    }
    catch (SdkError e) {
      return e.code;
    }
  }

  @Test
  public void makePoint_allowListEntryMayNameAnAction() {
    Map<String, Object> plain = fhMap("method", "GET",
        "parts", List.of("episode", "{id}"),
        "select", fhMap("exist", List.of("id")));
    Map<String, Object> audio = fhMap("method", "GET",
        "parts", List.of("episode", "{id}", "audio"),
        "select", fhMap("exist", List.of("id"), "$action", "audio"));
    List<Object> points = new ArrayList<>();
    points.add(plain);
    points.add(audio);
    Map<String, Object> record = fhMap("id", "e1");
    Map<String, Object> action = fhMap("$action", "audio", "id", "e1");

    assertTrue(audio == plPoint("episode.load:audio", action, points));
    assertEquals("point_op_allow", plPoint("episode.load:audio", record, points));
    assertTrue(audio == plPoint("Episode.Load:AUDIO", action, points));
    assertEquals("point_op_allow", plPoint("episode.load:video", action, points));
    assertTrue(audio == plPoint("episode.load", action, points));
    assertTrue(audio == plPoint("load", action, points));
    assertTrue(plain == plPoint("load", record, points));
    assertEquals("point_op_allow", plPoint("list", record, points));
  }

  // --- what a call passes ---------------------------------------------------

  enum Level {
    LOW, HIGH {
      @Override
      public String toString() {
        return "high";
      }
    }
  }

  record Home(String street, List<LocalDate> since) {
  }

  static final Instant DAY = Instant.parse("2026-01-02T03:04:05Z");

  @Test
  public void passed_aValueIsReadAsTheOneJsonHasForIt() {
    UUID id = UUID.randomUUID();
    Object[][] cases = {{DAY, "2026-01-02T03:04:05Z"}, {Date.from(DAY), "2026-01-02T03:04:05Z"},
        {LocalDate.of(2026, 1, 2), "2026-01-02"}, {LocalDateTime.of(2026, 1, 2, 3, 0), "2026-01-02T03:00:00"},
        {DAY.atZone(ZoneId.of("Asia/Tokyo")), "2026-01-02T12:04:05+09:00"}, {Year.of(2026), 2026},
        {id, id.toString()}, {Level.LOW, "LOW"}, {Level.HIGH, "high"}, {'c', "c"},
        {new StringBuilder("text"), "text"}, {new int[] {1, 2}, List.of(1, 2)},
        {new String[] {"a"}, List.of("a")}, {Set.of(DAY), List.of("2026-01-02T03:04:05Z")},
        {Optional.of(Level.HIGH), "high"}, {Optional.empty(), null},
        {Map.of(Level.HIGH, OptionalInt.of(1)), fhMap("high", 1)},
        {new PlEntity("e", List.of(fhMap("at", DAY))), fhMap("at", "2026-01-02T03:04:05Z")},
        {new Home("s", List.of(LocalDate.of(2026, 1, 2))),
            fhMap("street", "s", "since", List.of("2026-01-02"))}};
    for (Object[] each : cases) {
      assertEquals(each[1], Plain.plain(each[0]), String.valueOf(each[0]));
      assertEquals(fhMap("deep", Arrays.asList(each[1], null)),
          Plain.plain(fhMap("deep", Arrays.asList(each[0], null))), "within a list in a map");
    }
  }

  @Test
  public void passed_aValueThatNeedsNoChangeBytesAndAStreamStayTheSameObject() {
    byte[] bytes = {1};
    InputStream stream = new ByteArrayInputStream(bytes);
    Map<String, Object> given = fhMap("a", 1, "b", List.of(fhMap("c", 2.5)), "bytes", bytes,
        "stream", stream, "none", null);
    assertSame(given, Plain.plain(given));
    Map<String, Object> changed = (Map<String, Object>) Plain.plain(fhMap("bytes", bytes, "at", DAY));
    assertSame(bytes, changed.get("bytes"));
    assertEquals("2026-01-02T03:04:05Z", changed.get("at"));
  }

  @Test
  public void passed_anOperationReadsItsMatchAndItsDataSo() {
    ProjectNameSDK client = plClient(null);
    Context ctx = client.getUtility().makeContext.apply(fhMap("opname", "update",
        "reqdata", fhMap("due", DAY), "reqmatch", fhMap("id", Level.HIGH)), client.getRootCtx());
    assertEquals(fhMap("due", "2026-01-02T03:04:05Z"), ctx.reqdata);
    assertEquals(fhMap("id", "high"), ctx.reqmatch);
  }

  // The body a request goes out with, or the error's code and message.
  static Object sentBody(Object body) {
    return sentBody(body, null);
  }

  static Object sentBody(Object body, Map<String, Object> point) {
    ProjectNameSDK client = plClient(null);
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    ctx.point = point == null ? ctx.point : point;
    ctx.spec = new Spec(fhMap("base", "http://h", "path", "a", "method", "POST",
        "headers", fhMap("content-type", "application/json"), "body", body));
    try {
      return utility.makeFetchDef.apply(ctx).get("body");
    }
    catch (SdkError err) {
      return err.code + " " + err.getMessage();
    }
  }

  @Test
  public void passed_aBodyOfThemIsWrittenAsJsonAndATextGoesAsItIs() {
    Object[][] cases = {{fhMap("at", DAY, "nums", new double[] {1, 0.5}), "{\"at\":\"2026-01-02T03:04:05Z\",\"nums\":[1,0.5]}"},
        {Set.of(5), "[5]"}, {new Home("s", null), "{\"street\":\"s\",\"since\":null}"},
        {5, "5"}, {false, "false"}, {"a=1", "a=1"}, {new StringBuilder("a=1"), "a=1"}};
    for (Object[] each : cases) {
      assertEquals(each[1], sentBody(each[0]));
    }
  }

  @Test
  public void passed_aBodyWithAValueJsonHasNoFormForIsRefusedAndTheErrorNamesThePlace() {
    Map<String, Object> loop = fhMap("n", 1);
    loop.put("self", loop);
    Object[][] cases = {
        {fhMap("items", List.of(fhMap("v", new Object()))), "the value of \"items.0.v\" has no JSON form (java.lang.Object)"},
        {fhMap("file", new byte[] {1}), "the value of \"file\" has no JSON form (byte[])"},
        {loop, "the value of \"self\" has no JSON form (a circular reference)"}};
    for (Object[] each : cases) {
      String said = String.valueOf(sentBody(each[0]));
      assertTrue(said.startsWith("request_body_encode ") && said.contains("request body: " + each[1]), said);
    }
  }

  // Maps that each hold all of them.
  static Map<String, Object> linked() {
    List<Map<String, Object>> all = new ArrayList<>();
    for (int i = 0; i < 40; i++) {
      all.add(fhMap());
    }
    all.forEach((one) -> one.put("near", new ArrayList<>(all)));
    return all.get(0);
  }

  @Test
  public void passed_eachOfManyMapsThatHoldEachOtherIsReadOnce() {
    String wanted = "the value of \"near.0\" has no JSON form (a circular reference)";
    long start = System.nanoTime();
    String said = String.valueOf(sentBody(linked()));
    assertTrue(said.contains(wanted), said);
    for (String op : List.of("create", "update", "patch")) {
      // The second body is one that a hook sets.
      for (boolean set : new boolean[] {false, true}) {
        Driven driven = new Driven("`body.items`", true);
        driven.hook = (hooked, name) -> {
          if (set && "PreRequest".equals(name)) {
            hooked.spec.body = linked();
          }
        };
        try {
          assertSame(null, driven.run(op, set ? fhMap() : linked(), null), op + " sent it");
        }
        catch (RuntimeException err) {
          assertEquals("request_body_encode", fhErrCode(err), op);
          assertTrue(err.getMessage().contains(wanted), op + ": " + err.getMessage());
        }
      }
    }
    assertTrue(System.nanoTime() - start < 5_000_000_000L);
  }

  @Test
  public void passed_whatAHookSetsIsReadAsWhatACallPasses() {
    String at = "2026-01-02T03:04:05Z";
    String text = "2026-01-02T03%3A04%3A05Z";
    Map<String, String> places = Map.of("reqdata", "{\"v\":\"" + at + "\",\"w\":[1,2]}",
        "reqmatch", "?v=" + text + "&w=1&w=2", "query", "?v=" + text + "&w=1&w=2",
        "params", "/" + text + "/1,2", "headers", " " + at + " 1,2", "args", " " + at + " null w=1; w=2",
        // The SDK's own transport writes the text of these.
        "spec headers", "");
    places.forEach((place, wanted) -> {
      String op = "reqdata".equals(place) ? "create" : "load";
      String stage = Set.of("query", "params", "spec headers").contains(place) ? "PreRequest" : "PreSpec";
      Map<String, Object> val = fhMap("v", Instant.parse(at), "w", new int[] {1, 2});
      Driven driven = new Driven("`body.items`", true);
      driven.hook = (hooked, name) -> {
        if (stage.equals(name)) {
          switch (place) {
            case "reqdata" -> hooked.reqdata = new LinkedHashMap<>(val);
            case "reqmatch" -> hooked.reqmatch = new LinkedHashMap<>(val);
            case "headers" -> hooked.ctrl.headers = new LinkedHashMap<>(val);
            case "args" -> {
              hooked.point.put("args", fhMap("header", List.of(fhMap("name", "v")), "cookie", List.of(fhMap("name", "w"))));
              hooked.reqmatch = new LinkedHashMap<>(val);
            }
            case "query" -> hooked.spec.query = new LinkedHashMap<>(val);
            case "spec headers" -> hooked.spec.headers = new LinkedHashMap<>(val);
            default -> {
              hooked.spec.params = new LinkedHashMap<>(val);
              hooked.spec.path += "/{v}/{w}";
            }
          }
        }
      };
      if (null == driven.run(op, fhMap(), null)) {
        return;
      }
      Object headers = driven.asked.get("headers");
      String sent = driven.asked.get("url") + " " + driven.asked.get("body") + " "
          + Struct.getprop(headers, "v", null) + " " + Struct.getprop(headers, "w", null) + " "
          + Struct.getprop(headers, "cookie", null);
      assertTrue(sent.contains(wanted), place + ": " + sent);

      val.put("v", linked());
      long start = System.nanoTime();
      String said = assertThrows(SdkError.class,
          () -> driven.run(op, fhMap(), fhMap("explain", fhMap("on", true))), place).getMessage();
      String lacks = "reqdata".equals(place) ? "JSON form" : "text";
      assertTrue(said.contains("\"v.near.0\" has no " + lacks + " (a circular reference)"), place + ": " + said);
      assertTrue(System.nanoTime() - start < 5_000_000_000L, place);
    });
  }

  @Test
  public void passed_aWholeBodyJsonHasNoFormForIsTheTransportsToSend() {
    Object body = HttpRequest.BodyPublishers.ofString("a=1");
    assertSame(body, sentBody(body));
    String declared = String.valueOf(sentBody(body, fhMap("body", fhMap("kind", "json"))));
    assertTrue(declared.startsWith("request_body_encode "), declared);
    Map<String, Object> res = live(fhMap("base", "http://127.0.0.1:1"))
        .direct(fhMap("path", "a", "method", "POST", "body", body));
    assertEquals("request_body_encode", fhErrCode((RuntimeException) res.get("err")));
  }

  // What a direct call sends, its method, URL and one header, or the error's code.
  static Object asked(Map<String, Object> args, Map<String, Object> sdkopts) {
    List<Object> out = new ArrayList<>();
    BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
      out.addAll(Arrays.asList(fetchdef.get("method"), url,
          Struct.getprop(fetchdef.get("headers"), "x-a", null)));
      return fhResponse(200, fhMap(), null);
    };
    Map<String, Object> opts = fhMap("system", fhMap("fetch", fetch),
        "feature", fhMap("cache", fhMap("active", false)));
    opts.putAll(sdkopts);
    Map<String, Object> res = live(opts).direct(args);
    return res.get("err") == null ? out : fhErrCode((RuntimeException) res.get("err"));
  }

  static final Map<String, Object> ASKED = fhMap("path", "x/{id}", "method", "POST",
      "headers", fhMap("x-a", "one"), "query", fhMap("q", List.of(1, 2)), "params", fhMap("id", 7));

  @Test
  public void passed_aDirectCallTakesItsArgumentsInAnyFormThatHoldsNames() {
    List<Object> wanted = (List<Object>) asked(ASKED, fhMap());
    assertTrue(wanted.get(1).toString().endsWith("x/7?q=1&q=2") && "one".equals(wanted.get(2)), wanted.toString());
    Object[][] forms = {
        {HttpHeaders.of(Map.of("x-a", List.of("one")), (name, value) -> true),
            List.of(List.of("q", 1), List.of("q", 2)), List.of(Map.entry("id", 7))},
        {new String[][] {{"x-a", "one"}}, "q=1&q=2", Map.of("id", new BigInteger("7"))},
        {Map.of("x-a", "one"), "?q=1&q=2", fhMap("id", "7")}};
    for (Object[] form : forms) {
      Map<String, Object> args = fhMap("path", "x/{id}", "method", "POST", "query", form[1], "params", form[2]);
      args.put("headers", form[0]);
      assertEquals(wanted, asked(args, fhMap()));
      args.remove("headers");
      args.put("ctrl", fhMap("headers", form[0]));
      assertEquals(wanted, asked(args, fhMap()));
    }
  }

  @Test
  public void passed_aQueryGivenAsTextFollowsTheOneInThePath() {
    String url = ((List<?>) asked(fhMap("path", "x?z=0#end", "query", "q=1"), fhMap())).get(1).toString();
    assertEquals("?z=0&q=1#end", url.substring(url.indexOf('?')));
  }

  @Test
  public void passed_aDirectCallReadsANullArgumentAsOneNotGiven() {
    Object given = asked(fhMap("path", null, "method", null, "headers", null, "query", null, "params", null, "body", null),
        fhMap());
    assertEquals(asked(fhMap(), fhMap()), given);
  }

  @Test
  public void passed_aNullInAListOrAMapOfTheQueryGoesOutEmptyAndANullAloneIsNotSent() {
    Object query = fhMap("m", fhMap("a", 1, "b", null), "q", java.util.Arrays.asList("a", null, "b"), "z", null);
    String url = ((List<?>) asked(fhMap("path", "x", "query", query), fhMap())).get(1).toString();
    assertTrue(url.endsWith("x?a=1&b=&q=a&q=&q=b"), url);
  }

  @Test
  public void passed_aListOrAMapInAPathGoesOutInTheSimpleStyleAndAnEmptyOneFillsNothing() {
    Object[][] cases = {{List.of("a", "b c"), "a,b%20c"}, {new int[] {1, 2}, "1,2"},
        {fhMap("r", 1, "g", true, "n", null), "g,true,r,1"}, {"a,b", "a%2Cb"}};
    for (Object[] each : cases) {
      Object sent = asked(fhMap("path", "x/{id}", "params", fhMap("id", each[0])), fhMap());
      assertTrue(sent.toString().contains("x/" + each[1]), sent.toString());
    }
    assertEquals("url_param_missing",
        asked(fhMap("path", "x/{id}", "params", fhMap("id", List.of())), fhMap()));
  }

  @Test
  public void passed_aHeaderGoesOutAsTextWhateverTheCallGives() {
    Object[][] cases = {{5, "5"}, {2.5, "2.5"}, {false, "false"}, {List.of("a", 1), "a,1"},
        {fhMap("a", 1), "a,1"}, {DAY, "2026-01-02T03:04:05Z"}};
    for (Object[] each : cases) {
      assertEquals(each[1], ((List<?>) asked(fhMap("path", "x", "headers", fhMap("x-a", each[0])), fhMap())).get(2));
    }
    ProjectNameSDK client = plClient(null);
    Context ctx = plCtx(client, client.getUtility(), null);
    ctx.ctrl.headers = fhMap("Cookie", List.of("a=1", "b=2"));
    ctx.reqmatch = fhMap("tags", List.of("a", "b"));
    ctx.point = fhMap("args", fhMap("header", List.of(fhMap("name", "tags", "orig", "X-Tags", "kind", "header"))));
    Map<String, Object> headers = client.getUtility().prepareHeaders.apply(ctx);
    assertEquals("a=1; b=2", headers.get("Cookie"));
    assertEquals("a,b", headers.get("x-tags"));
  }

  // An id of a program's own type.
  record Id(String value) {
    public String toString() {
      return value;
    }
  }

  static final class Key {
    public String toString() {
      return "r2";
    }
  }

  record Span(int from, int to) {
  }

  @Test
  public void passed_aRecordWithATextOfItsOwnIsThatTextInAUrlAndAHeaderAndItsPartsInABody() {
    Object[][] cases = {{new Id("a 1"), "a%201", "q=a%201", "a 1", "{\"value\":\"a 1\"}"},
        {new Span(1, 2), "from,1,to,2", "from=1&to=2", "from,1,to,2", "{\"from\":1,\"to\":2}"}};
    for (Object[] each : cases) {
      List<?> sent = (List<?>) asked(fhMap("path", "x/{id}", "params", fhMap("id", each[0]),
          "query", fhMap("q", each[0]), "headers", fhMap("x-a", each[0])), fhMap());
      assertTrue(sent.get(1).toString().endsWith("x/" + each[1] + "?" + each[2]), sent.toString());
      assertEquals(each[3], sent.get(2));
      assertEquals("{\"v\":" + each[4] + "}", sentBody(fhMap("v", each[0])));
    }
    assertEquals("q=a%201", cookies(new Id("a 1")));
    for (Object id : List.of(new Id("r2"), new Key())) {
      assertEquals(List.of("r2,2?q=r2&q=2", "r2,2", "q=r2; q=2"), sentIn(List.of(id, 2)));
      assertEquals(List.of("a,r2?a=r2", "a,r2", "a=r2"), sentIn(fhMap("a", id)));
    }
  }

  // The cookie header of a call that gives one cookie argument.
  static Object cookies(Object val) {
    ProjectNameSDK client = plClient(null);
    Context ctx = plCtx(client, client.getUtility(), null);
    ctx.reqmatch = fhMap("q", val);
    ctx.point = fhMap("args", fhMap("cookie", List.of(fhMap("name", "q", "orig", "q", "kind", "cookie"))));
    return client.getUtility().prepareHeaders.apply(ctx).get("cookie");
  }

  // What a value goes out as: in the path and a query, a header and a cookie.
  static List<Object> sentIn(Object val) {
    List<?> sent = (List<?>) asked(fhMap("path", "x/{id}", "params", fhMap("id", val),
        "query", fhMap("q", val), "headers", fhMap("x-a", val)), fhMap());
    String url = sent.get(1).toString();
    return List.of(url.substring(url.lastIndexOf("x/") + 2), sent.get(2), cookies(val));
  }

  @Test
  public void passed_aListOrAMapInsideAnotherGoesOutAsItsJsonText() {
    String held = "{\"t\":\"a\\\"b, c\",\"n\":null,\"d\":\"2026-01-02T03:04:05Z\"}";
    Object[][] cases = {
        {fhMap("a", fhMap("b", 1)), List.of("a", "{\"b\":1}"), List.of("a", "{\"b\":1}")},
        {List.of(fhMap("a", 1), 2), List.of("{\"a\":1}", "2"), List.of("q", "{\"a\":1}", "q", "2")},
        {new int[][] {{1, 2}, {3}}, List.of("[1,2]", "[3]"), List.of("q", "[1,2]", "q", "[3]")},
        {fhMap("a", List.of(1, 2.5)), List.of("a", "[1,2.5]"), List.of("a", "[1,2.5]")},
        {List.of(List.of(), fhMap()), List.of("[]", "{}"), List.of("q", "[]", "q", "{}")},
        {List.of(fhMap("t", "a\"b, c", "n", null, "d", DAY)), List.of(held), List.of("q", held)},
        {fhMap("a", List.of(new Span(1, 2), new Id("r"))), List.of("a", "[{\"from\":1,\"to\":2},{\"value\":\"r\"}]"),
            List.of("a", "[{\"from\":1,\"to\":2},{\"value\":\"r\"}]")}};
    for (Object[] each : cases) {
      List<String> items = (List<String>) each[1];
      List<String> named = (List<String>) each[2];
      List<String> pairs = new ArrayList<>();
      for (int i = 0; i < named.size(); i += 2) {
        pairs.add(named.get(i) + "=" + Struct.escurl(named.get(i + 1)));
      }
      String path = String.join(",", items.stream().map(Struct::escurl).toList());
      assertEquals(List.of(path + "?" + String.join("&", pairs), String.join(",", items), String.join("; ", pairs)),
          sentIn(each[0]));
    }
  }

  // The query of a request whose one argument is declared so, or the refusal.
  static String queryOf(Object val, Object style, Object explode) {
    ProjectNameSDK client = plClient(null);
    Context ctx = plCtx(client, client.getUtility(), null);
    ctx.point = fhMap("args", fhMap("query",
        List.of(fhMap("name", "q", "orig", "q", "style", style, "explode", explode))));
    ctx.spec = new Spec(fhMap("base", "http://h", "path", "a", "query", fhMap("q", val)));
    try {
      return client.getUtility().makeFetchDef.apply(ctx).get("url").toString().replaceFirst("[^?]*[?]", "");
    }
    catch (SdkError err) {
      return refusal(err);
    }
  }

  @Test
  public void passed_aListOrAMapInsideAnotherUnderEachStyleOfAQuery() {
    String one = Struct.escurl("{\"b\":1}");
    String two = Struct.escurl("[1,2]");
    Object names = fhMap("a", fhMap("b", 1), "c", List.of(1, 2));
    Object list = List.of(fhMap("b", 1), List.of(1, 2), 3);
    Object[][] cases = {{names, null, null, "a=" + one + "&c=" + two},
        {names, "form", false, "q=a," + one + ",c," + two}, {list, "form", false, "q=" + one + "," + two + ",3"},
        {list, "spaceDelimited", false, "q=" + one + "%20" + two + "%203"},
        {list, "pipeDelimited", false, "q=" + one + "%7C" + two + "%7C3"},
        {list, "tabDelimited", false, "q=" + one + "%09" + two + "%093"}};
    for (Object[] each : cases) {
      assertEquals(each[3], queryOf(each[0], each[1], each[2]), String.valueOf(each[1]));
    }
  }

  @Test
  public void passed_underDeepObjectAListOfPlainValuesInAMapIsItsItems() {
    Object[][] cases = {{new int[] {500, 1000}, "500,1000"}, {Arrays.asList("Brand", "a, b"), "Brand,a, b"},
        {Arrays.asList(1, null, true), "1,true"}, {List.of(new Id("r 2"), DAY), "r 2,2026-01-02T03:04:05Z"},
        {null, ""}};
    for (Object[] each : cases) {
      assertEquals("q%5Ba%5D=" + Struct.escurl(each[1].toString()) + "&q%5Bz%5D=1",
          queryOf(fhMap("a", each[0], "z", 1), "deepObject", null));
    }
    for (Object none : new Object[] {List.of(), Arrays.asList((Object) null)}) {
      assertEquals("q%5Bz%5D=1", queryOf(fhMap("a", none, "z", 1), "deepObject", null));
    }
    assertEquals(noText("q.a.1", "java.lang.Object"),
        queryOf(fhMap("a", List.of(1, new Object())), "deepObject", null));
  }

  // What has no text, with where in it that is and what the error calls it.
  static Object[][] withoutText(ProjectNameSDK client) {
    Map<String, Object> loop = fhMap("n", 1);
    loop.put("self", loop);
    List<Object> ring = new ArrayList<>(List.of(1));
    ring.add(ring);
    Supplier<Object> call = () -> 1;
    InputStream stream = new ByteArrayInputStream(new byte[] {1});
    Object source = client.binary.bytes(new byte[] {1}, null);
    return new Object[][] {{call, "", call}, {new Object(), "", "java.lang.Object"},
        {new byte[] {1}, "", "byte[]"}, {stream, "", stream}, {source, "", source},
        {loop, ".self", "a circular reference"}, {ring, ".1", "a circular reference"},
        {List.of(loop), ".0.self", "a circular reference"}, {List.of(1, call), ".1", call},
        {Set.of(call), ".0", call}, {Optional.of(call), "", call}, {fhMap("a", new Object()), ".a", "java.lang.Object"},
        {fhMap("a", List.of(fhMap("b", call))), ".a.0.b", call},
        {List.of(List.of(new Key())), ".0.0", new Key()}, {List.of(fhMap("k", source)), ".0.k", source}};
  }

  static String noText(String at, Object kind) {
    return "request_param_encode the value of \"" + at + "\" has no text ("
        + (kind instanceof String text ? text : kind.getClass().getTypeName()) + ")";
  }

  static String refusal(Object err) {
    String said = err instanceof RuntimeException raised ? raised.getMessage() : "";
    return fhErrCode((RuntimeException) err) + " " + said.substring(Math.max(0, said.indexOf("the value of ")));
  }

  @Test
  public void passed_aRawRequestRefusesAValueWithoutAText() {
    Driven driven = new Driven("`body.items`", true);
    for (Object[] each : withoutText(driven.client)) {
      Object val = each[0];
      for (Map<String, Object> args : List.of(fhMap("path", "x/{v}", "params", fhMap("v", val)),
          fhMap("path", "x", "query", fhMap("q", 1, "v", val)), fhMap("path", "x", "headers", fhMap("v", val)),
          fhMap("path", "x", "ctrl", fhMap("headers", fhMap("v", val))))) {
        String wanted = noText("v" + each[1], each[2]);
        Map<String, Object> res = driven.client.direct(args);
        assertEquals(false, res.get("ok"), wanted);
        assertEquals(wanted, refusal(res.get("err")), args.keySet().toString());
        assertEquals(wanted, refusal(assertThrows(SdkError.class, () -> driven.client.prepare(args))));
      }
    }
    assertEquals(List.of(), driven.sent);
  }

  @Test
  public void passed_anOperationRefusesAValueWithoutATextByTheNameItsCallGivesIt() {
    for (String op : SINGLE.keySet()) {
      Driven driven = new Driven("`body.items`", true);
      BiConsumer<Context, String> byId = (hooked, name) -> {
        if ("PrePoint".equals(name)) {
          Map<String, Object> point = (Map<String, Object>) hooked.out.get("point");
          Function<String, Object> declared = (arg) -> List.of(fhMap("name", arg, "orig", "X-" + arg));
          point.put("parts", List.of("a", "{id}"));
          point.put("args", fhMap("params", List.of(fhMap("name", "id", "orig", "id", "reqd", true)),
              "query", declared.apply("filter"), "header", declared.apply("trace"), "cookie", declared.apply("sid")));
        }
      };
      driven.hook = byId;
      Entity ent = driven.run(op, fhMap("id", "i1"), null);
      if (null == ent) {
        continue;
      }
      driven.sent.clear();
      for (Object[] each : withoutText(driven.client)) {
        Object val = each[0];
        BiFunction<Map<String, Object>, Map<String, Object>, String> raised = (args, headers) -> refusal(
            assertThrows(SdkError.class, () -> driven.call(ent.make(), op, args, fhMap("headers", headers)), op));
        for (String name : List.of("id", "filter", "trace", "sid")) {
          Map<String, Object> args = fhMap("id", "i1");
          args.put(name, val);
          String said = raised.apply(args, null);
          // A source given as an argument is refused earlier, as one in any field that is not binary.
          assertTrue(said.equals(noText(name + each[1], each[2])) || said.startsWith("binary_source_refused "), said);
        }
        assertEquals(noText("x-a" + each[1], each[2]), raised.apply(fhMap("id", "i1"), fhMap("x-a", val)), op);
        for (String place : List.of("params", "query", "headers")) {
          driven.hook = (hooked, name) -> {
            byId.accept(hooked, name);
            if ("PreRequest".equals(name)) {
              Map.of("params", hooked.spec.params, "query", hooked.spec.query, "headers", hooked.spec.headers)
                  .get(place).put("v", val);
            }
          };
          assertEquals(noText("v" + each[1], each[2]), raised.apply(fhMap("id", "i1"), null), op + " " + place);
          driven.hook = byId;
        }
        Entity held = ent.make();
        held.match(fhMap("id", val));
        assertTrue(held.match() instanceof Map, "the match reads back");
        String said = refusal(assertThrows(SdkError.class, () -> driven.call(held, op, fhMap(), null), op));
        assertTrue(said.equals(noText("id" + each[1], each[2])) || said.startsWith("binary_source_refused "), said);
      }
      assertEquals(List.of(), driven.sent, op);
    }
  }

  @Test
  public void passed_testModeRefusesItTooAndRetryDoesNotRepeatIt() {
    List<Object> waits = new ArrayList<>();
    Driven driven = new Driven("`body.items`", true, fhMap("test", fhMap("active", true),
        "cache", fhMap("active", fhHasFeature("cache")), "retry", fhMap("active", fhHasFeature("retry"),
            "sleep", (IntConsumer) waits::add)));
    for (String op : List.of("load", "remove")) {
      try {
        assertSame(null, driven.run(op, fhMap("q", new Object()), null), op + " was answered");
      }
      catch (SdkError err) {
        assertEquals(noText("q", "java.lang.Object"), refusal(err), op);
      }
    }
    assertEquals(List.of(), waits);
  }

  // The record of a form or a multipart body that holds one field, or the
  // error's code and message. The definition declares the field named file binary.
  static String record(String kind, String name, Object val) {
    return record(kind, name, val, null);
  }

  static String record(String kind, String name, Object val, String style) {
    ProjectNameSDK client = plClient(null);
    Context ctx = plCtx(client, client.getUtility(), null);
    ctx.op = new JAVAPACKAGE.core.Operation(fhMap("name", "create", "input", "data"));
    ctx.point = fhMap("transform", fhMap("req", "`reqdata`"), "body", fhMap("kind", kind,
        "fields", List.of(fhMap("name", name, "binary", "file".equals(name), "style", style))));
    ctx.reqdata = fhMap(name, val);
    ctx.spec = new Spec(fhMap("headers", fhMap()));
    try {
      Object body = client.getUtility().prepareBody.apply(ctx);
      return body instanceof byte[] bytes ? new String(bytes, StandardCharsets.UTF_8) : String.valueOf(body);
    }
    catch (SdkError err) {
      return err.code + " " + err.getMessage();
    }
  }

  @Test
  public void passed_aFormFieldWithoutAJsonFormIsRefused() {
    Assumptions.assumeTrue(plClient(null).getUtility().codec.containsKey("form"), "this SDK sends no form");
    assertEquals("v=%7B%22a%22%3A%7B%22value%22%3A%22r%22%7D%7D&v=%5B%22a%22%2C2%5D&v=b&v=5",
        record("form", "v", List.of(fhMap("a", new Id("r")), List.of("a", 2), "b", 5)));
    Map<String, Object> loop = fhMap("n", 1);
    loop.put("self", loop);
    Object[][] cases = {{new Object(), "", "java.lang.Object"}, {loop, ".self", "a circular reference"},
        {List.of(1, new Key()), ".1", new Key().getClass().getTypeName()},
        {fhMap("at", List.of(new byte[] {1})), ".at.0", "byte[]"},
        {new ByteArrayInputStream(new byte[] {1}), "", "java.io.ByteArrayInputStream"}};
    for (Object[] each : cases) {
      String said = record("form", "v", each[0]);
      assertTrue(said.startsWith("request_body_encode ") && said.endsWith("request body: the value of \"v" + each[1]
          + "\" has no JSON form (" + each[2] + ")"), said);
    }
  }

  // Pairs with each name and value escaped.
  static String escaped(String pairs, Function<String, String> escape) {
    return Pattern.compile("[^=&]+").matcher(pairs).replaceAll((part) -> escape.apply(part.group()));
  }

  @Test
  public void passed_underDeepObjectAListOrAMapGoesOutInBrackets() {
    ProjectNameSDK client = plClient(null);
    List<String> kinds = List.of("form", "multipart").stream().filter(client.getUtility().codec::containsKey).toList();
    // A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
    Object[][] cases = {{"x y", "q=x y"}, {fhMap("b", 1, "c d", "x y"), "q[b]=1&q[c d]=x y"},
        {fhMap("b", fhMap("d", fhMap("e", true), "c", 2)), "q[b][d][e]=true&q[b][c]=2"},
        {List.of("x y", 2, false), "q[]=x y&q[]=2&q[]=false"}, {new int[] {1, 2}, "q[]=1&q[]=2"},
        {List.of(fhMap("b", "p", "c", 2), fhMap("b", "r")), "q[0][b]=p&q[0][c]=2&q[1][b]=r"},
        {List.of(1, fhMap("b", 2), "c"), "q[0]=1&q[1][b]=2&q[2]=c"},
        {List.of(List.of(1, 2), List.of(3)), "q[0][]=1&q[0][]=2&q[1][]=3"},
        {fhMap("b", List.of(1, "x y")), "q[b][]=1&q[b][]=x y", "q[b]=1,x y"},
        {fhMap("b", fhMap("c", List.of(1, 2))), "q[b][c][]=1&q[b][c][]=2"},
        {fhMap("b", List.of(fhMap("c", 1, "d", List.of(2, 3)), 4)),
            "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4"},
        {fhMap("b", List.of(List.of(1), 2)), "q[b][0][]=1&q[b][1]=2"}, {Arrays.asList(null, 1), "q[]=1"},
        {Arrays.asList(null, fhMap("b", 1, "c", null)), "q[1][b]=1"},
        {fhMap("b", null, "c", fhMap("d", null), "e", Arrays.asList((Object) null)), "", "q[b]="},
        {fhMap(), ""}, {List.of(), ""}, {fhMap("b", fhMap(), "c", List.of(), "d", List.of(fhMap())), ""},
        {fhMap("b", "", "c", List.of("")), "q[b]=&q[c][]=", "q[b]=&q[c]="},
        {fhMap("b", DAY, "c", List.of(fhMap("d", 9007199254740993L))), "q[b]=" + DAY + "&q[c][0][d]=9007199254740993"},
        {fhMap("b", new Id("5"), "c", List.of(new Id("6"), fhMap("d", new Id("7")))),
            "q[b][value]=5&q[c][0][value]=6&q[c][1][d][value]=7", "q[b]=5&q[c][0]=6&q[c][1][d]=7"}};
    for (Object[] each : cases) {
      String query = each[each.length - 1].toString();
      String about = query + " from " + each[0];
      for (Object explode : new Object[] {null, false}) {
        String want = escaped(query, Struct::escurl);
        assertEquals(want.isEmpty() ? "http://h/a" : want, queryOf(each[0], "deepObject", explode), about);
      }
      for (String kind : kinds) {
        String want = escaped(each[1].toString(), (text) -> URLEncoder.encode(text, StandardCharsets.UTF_8));
        String said = record(kind, "q", each[0], "deepObject");
        if ("multipart".equals(kind)) {
          String edge = said.split("\r\n", 2)[0].replaceFirst("--$", "");
          want = Pattern.compile("([^=&]+)=([^&]*)&?").matcher(each[1].toString()).replaceAll((pair) -> edge
              + "\r\nContent-Disposition: form-data; name=\"" + pair.group(1) + "\"\r\n\r\n" + pair.group(2) + "\r\n")
              + edge + "--\r\n";
        }
        assertEquals(want, said, about);
      }
    }

    Object deep = List.of(fhMap("b", new Object()));
    assertEquals(noText("q.a.0.b", "java.lang.Object"), queryOf(fhMap("a", deep), "deepObject", null));
    Object source = client.binary.bytes(new byte[] {1}, null);
    for (String kind : kinds) {
      for (Object[] each : new Object[][] {{"q", "q.0.b", "java.lang.Object", deep},
          {"file", "file.b", source.getClass().getTypeName(), fhMap("b", source)}}) {
        String said = record(kind, each[0].toString(), each[3], "deepObject");
        assertTrue(said.startsWith("request_body_encode ") && said.endsWith("request body: the value of \"" + each[1]
            + "\" has no JSON form (" + each[2] + ")"), said);
      }
    }
  }

  @Test
  public void passed_aFileOfAMultipartIsTakenOrRefusedAsAWholeBodyIs() throws IOException {
    ProjectNameSDK client = plClient(null);
    Assumptions.assumeTrue(client.getUtility().codec.containsKey("multipart"), "this SDK sends no multipart");
    byte[] text = "hi".getBytes(StandardCharsets.UTF_8);
    Object[][] cases = {{"hi", List.of("hi")}, {new StringBuilder("hi"), List.of("hi")}, {text, List.of("hi")},
        {ByteBuffer.wrap(text), List.of("hi")}, {client.binary.bytes(text, null), List.of("hi")}, {7, List.of("7")},
        {2.5, List.of("2.5")}, {true, List.of("true")}, {fhMap("a", List.of(1)), List.of("{\"a\":[1]}")},
        {new Id("r"), List.of("{\"value\":\"r\"}")}, {DAY, List.of("2026-01-02T03:04:05Z")},
        {Arrays.asList("a", null, 2), List.of("a", "2")}};
    for (Object[] each : cases) {
      List<String> parts = new ArrayList<>();
      for (String part : record("multipart", "file", each[0]).split("\r\n--")) {
        String[] split = part.split("\r\n\r\n", 2);
        if (2 == split.length) {
          parts.add(split[1]);
        }
      }
      assertEquals(each[1], parts, each[0].getClass().getTypeName());
    }
    for (Object val : List.of(new StringReader("x"), new ByteArrayInputStream(text), List.of("a", new StringReader("x")))) {
      String said = record("multipart", "file", val);
      assertTrue(said.startsWith("binary_feature_inactive ") && said.endsWith("The multipart field \"file\" holds a "
          + "stream, which needs the binary feature: pass bytes or a source."), said);
    }
    Path path = Path.of("a.txt");
    Object[][] refused = {{path.toFile(), "", "java.io.File"}, {path, "", path.getClass().getTypeName()},
        {new Key(), "", new Key().getClass().getTypeName()}, {List.of("a", new Object()), ".1", "java.lang.Object"},
        {fhMap("of", new StringReader("x")), ".of", "java.io.StringReader"}};
    for (Object[] each : refused) {
      String said = record("multipart", "file", each[0]);
      assertTrue(said.startsWith("request_body_encode ") && said.endsWith("request body: the value of \"file" + each[1]
          + "\" has no JSON form (" + each[2] + ")"), said);
    }
  }

  @Test
  public void passed_anOperationPutsThatTextInItsPathAndTheRecordsPartsInItsBody() {
    for (String op : SINGLE.keySet()) {
      Driven driven = new Driven("`body.items`", true);
      driven.hook = (hooked, name) -> {
        if ("PrePoint".equals(name)) {
          Map<String, Object> point = (Map<String, Object>) hooked.out.get("point");
          point.put("parts", List.of("a", "{id}"));
          point.put("args", fhMap("params", List.of(fhMap("name", "id", "orig", "id", "reqd", true))));
        }
      };
      Entity ent = driven.run(op, fhMap("id", new Id("r1"), "n", new Id("n1")), null);
      if (null == ent) {
        continue;
      }
      boolean writes = Set.of("create", "update", "patch").contains(op);
      assertEquals("http://h/a/r1" + (writes ? "" : "?n=n1"), driven.asked.get("url"), op);
      assertEquals(writes ? "{\"id\":{\"value\":\"r1\"},\"n\":{\"value\":\"n1\"}}" : null, driven.asked.get("body"), op);
      ent.match(fhMap("id", new Id("r2")));
      driven.call(ent, op, fhMap(), null);
      assertEquals("http://h/a/r2", driven.asked.get("url"), op + " with the entity's own match");
    }
  }

  @Test
  public void passed_testModeFindsTheRecordSuchAnIdNames() {
    ProjectNameSDK plain = ProjectNameSDK.testSDK(null, null);
    for (Entity ent : plEntities(plain)) {
      Object points = Struct.getpath(plain.getRootCtx().config,
          List.of("entity", ent.getName(), "op", "load", "points"));
      Object point = Struct.getelem(points, 0, null);
      Object args = Struct.getprop(point, "args", null);
      if (1 == Struct.size(points) && 1 == Struct.size(Struct.getprop(args, "params", null))
          && "id".equals(Struct.getpath(args, "params.0.name")) && null == Struct.getprop(args, "query", null)
          && null == Struct.getprop(Struct.getprop(point, "select", null), "$action", null)
          && !"raw".equals(Struct.getpath(point, "response.kind"))) {
        ProjectNameSDK client = ProjectNameSDK.testSDK(
            fhMap("entity", fhMap(ent.getName(), fhMap("r1", fhMap("id", "r1"), "r2", fhMap("id", "r2")))), null);
        Entity held = plEntities(client).stream().filter((one) -> ent.getName().equals(one.getName())).findFirst().get();
        for (Object id : List.of(new Id("r2"), new Key())) {
          Entity found = (Entity) ((SdkEntity) held).load(fhMap("id", id), null);
          assertEquals("r2", ((Map<String, Object>) found.data()).get("id"));
        }
        return;
      }
    }
    Assumptions.abort("this SDK has no record loaded by its id alone");
  }

  @Test
  public void passed_aGraphqlArgumentIsThatTextAndAnInputObjectHoldsTheRecordsParts() {
    ProjectNameSDK client = plClient(null);
    Context ctx = plCtx(client, client.getUtility(), null);
    ctx.op = new JAVAPACKAGE.core.Operation(fhMap("name", "update", "input", "data"));
    ctx.point = fhMap("args", fhMap("params", List.of(fhMap("name", "id"), fhMap("name", "line"))),
        "graphql", fhMap("doc", "doc", "vars", List.of(fhMap("name", "noteId", "from", "id"),
            fhMap("name", "line", "from", "line", "json", true), fhMap("name", "input", "from", ""))));
    Id line = new Id("n1");
    for (Object id : List.of(new Id("r2"), new Key())) {
      ctx.reqdata = fhMap("id", id, "line", line, "n", line);
      assertEquals(fhMap("query", "doc", "variables", fhMap("noteId", "r2", "line", line, "input", fhMap("n", line))),
          client.getUtility().graphqlBody.apply(ctx));
    }
  }

  @Test
  public void passed_aGraphqlVariableIsTheCallsElseTheEntitysAndElseLeftOut() {
    ProjectNameSDK client = plClient(null);
    Context ctx = plCtx(client, client.getUtility(), null);
    ctx.op = new JAVAPACKAGE.core.Operation(fhMap("name", "update", "input", "data"));
    ctx.point = fhMap("args", fhMap("params", List.of(fhMap("name", "id"), fhMap("name", "after"))),
        "graphql", fhMap("doc", "doc", "vars", List.of(fhMap("name", "id", "from", "id"),
            fhMap("name", "after", "from", "after"), fhMap("name", "input", "from", ""))));
    ctx.reqdata = fhMap("title", "T");
    ctx.data = fhMap("id", "i1", "title", "S");
    assertEquals(fhMap("query", "doc", "variables", fhMap("id", "i1", "input", fhMap("title", "T"))),
        client.getUtility().graphqlBody.apply(ctx));
  }

  // A double holds 2^53 and the number after it as one.
  @Test
  public void passed_aNumberGoesOutAsJavaScriptWritesIt() {
    Object[][] cases = {{12345678.9, "12345678.9"}, {0.0005, "0.0005"}, {0.00005, "0.00005"},
        {0.000001, "0.000001"}, {0.0000005, "5e-7"}, {-0.0000000015, "-1.5e-9"},
        {1767225600.123456, "1767225600.123456"}, {0.1 + 0.2, "0.30000000000000004"}, {2.0, "2"}, {-0.0, "0"},
        {1e20, "100000000000000000000"}, {123456789012345683968.0, "123456789012345680000"}, {1e21, "1e+21"},
        {1.5e300, "1.5e+300"}, {0.1f, "0.1"}, {9007199254740993L, "9007199254740993"},
        {-9007199254740993L, "-9007199254740993"}, {new BigInteger("18446744073709551615"), "18446744073709551615"},
        {new BigDecimal("0.00005"), "0.00005"}, {new BigDecimal("5E-7"), "5e-7"}, {new BigDecimal("1E+3"), "1000"},
        {new BigDecimal("2.50"), "2.50"}, {new BigDecimal("1E+30"), "1e+30"},
        {new BigDecimal("12345678901234567890.5"), "12345678901234567890.5"},
        {Double.NaN, "NaN"}, {Double.POSITIVE_INFINITY, "Infinity"}, {Float.NEGATIVE_INFINITY, "-Infinity"}};
    for (Object[] each : cases) {
      String text = Struct.escurl(each[1].toString());
      List<?> sent = (List<?>) asked(fhMap("path", "x/{id}", "params", fhMap("id", each[0]),
          "query", fhMap("q", List.of(each[0], 1)), "headers", fhMap("x-a", each[0])), fhMap());
      assertTrue(sent.get(1).toString().endsWith("x/" + text + "?q=" + text + "&q=1"), sent + " for " + each[1]);
      assertEquals(each[1], sent.get(2));
      ProjectNameSDK client = plClient(null);
      Context ctx = plCtx(client, client.getUtility(), null);
      ctx.reqmatch = fhMap("sid", each[0]);
      ctx.point = fhMap("args", fhMap("cookie", List.of(fhMap("name", "sid", "orig", "sid", "kind", "cookie"))));
      Map<String, Object> headers = client.getUtility().prepareHeaders.apply(ctx);
      assertTrue(headers.containsValue("sid=" + text), headers.toString());
      assertEquals(each[1], Binary.itemText(each[0]), "a form");
    }
  }

  @Test
  public void passed_aDirectCallRefusesAnArgumentThatHoldsNoNames() {
    for (Map<String, Object> args : List.of(fhMap("path", "x", "headers", "X-A: 1"),
        fhMap("path", "x", "query", 5), fhMap("path", "x", "params", List.of("id")))) {
      assertEquals("request_args_invalid", asked(args, fhMap()));
    }
  }

  @Test
  public void passed_theHeadersAndParamsOptionsTakeTheSameForms() {
    Assumptions.assumeTrue(Option.OPTION.get("headers").active() && Option.OPTION.get("params").active(),
        "this SDK settles one of the options itself");
    Map<String, Object> args = fhMap("path", "x/{id}");
    List<Object> wanted = (List<Object>) asked(args, fhMap("headers", fhMap("x-a", "one"), "params", fhMap("id", 7)));
    assertTrue(wanted.get(1).toString().endsWith("x/7") && "one".equals(wanted.get(2)), wanted.toString());
    assertEquals(wanted, asked(args, fhMap("params", List.of(Map.entry("id", 7)),
        "headers", HttpHeaders.of(Map.of("x-a", List.of("one")), (name, value) -> true))));
    assertEquals(wanted, asked(args, fhMap("params", Map.of("id", 7), "headers", new String[][] {{"x-a", "one"}})));
  }

  @Test
  public void resultBody_readsAFilePointsJsonErrorPastAByteOrderMark() {
    ProjectNameSDK client = plClient(null);
    Context ctx = plCtx(client, client.getUtility(), null);
    byte[] body = "\uFEFF{\"id\":\"e1\"}".getBytes(java.nio.charset.StandardCharsets.UTF_8);
    ctx.point = fhMap("response", fhMap("kind", "raw", "binary", true));
    ctx.response = new Response(fhMap("status", 422, "stream", new java.io.ByteArrayInputStream(body)));
    ctx.result = new Result(fhMap("status", 422));
    client.getUtility().resultBody.apply(ctx);
    assertEquals(fhMap("id", "e1"), ctx.result.body);
  }

  // --- an answer and its body --------------------------------------------------
  // A transport may answer with its json alone, as the README's does.

  // An answer, its json, what an operation and a raw request make of it, and
  // the calls of json in two of each, without the cache and with it.
  record Answer(String name, Map<String, Object> more, Supplier<Object> json,
      List<Object> operation, List<Object> direct, int calls, int cached) {
  }

  static List<Answer> answers() {
    Supplier<Object> item = () -> fhMap("id", "mock01");
    Supplier<Object> noJson = () -> Json.parse("no json");
    Supplier<Object> cut = () -> {
      throw new UncheckedIOException(new IOException("cut off"));
    };
    List<Object> read = Arrays.asList(true, fhMap("id", "mock01"), null);
    List<Object> none = Arrays.asList(true, null, null);
    List<Object> unreadable = Arrays.asList(false, null, "response_json_invalid");
    List<Object> unread = Arrays.asList(false, null, "response_body_read");
    List<Object> refused = Arrays.asList(false, null, "request_status");
    return List.of(
        new Answer("one that names no body", fhMap(), item, read, read, 4, 2),
        new Answer("a null body", fhMap("body", null), item, none, none, 0, 0),
        new Answer("a 204", fhMap("status", 204), item, none, none, 0, 0),
        new Answer("no length", fhMap("headers", fhMap("Content-Length", "0")), item, none, none, 0, 0),
        new Answer("a json that fails", fhMap(), noJson, unreadable, unreadable, 4, 4),
        new Answer("a body that is cut off", fhMap(), cut, unread, unread, 4, 4),
        new Answer("an HTTP failure", fhMap("status", 500), noJson, refused, refused, 4, 4),
        new Answer("an HTTP failure that is cut off", fhMap("status", 500), cut, refused, refused, 4, 4),
        new Answer("an HTTP failure that names a body", fhMap("status", 500, "body", "x"), noJson,
            refused, refused, 4, 4));
  }

  static List<Object> readAnswer(Answer answer, Map<String, Object> feature) {
    int[] calls = {0};
    BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
      Map<String, Object> res = fhMap("status", 200, "statusText", "OK", "headers", fhMap(),
          "json", (Supplier<Object>) () -> {
            calls[0]++;
            return answer.json().get();
          });
      res.putAll(answer.more());
      return res;
    };
    // A project may start retry or the cache for every client.
    feature.put("retry", fhMap("active", false));
    feature.putIfAbsent("cache", fhMap("active", false));
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(
        fhMap("base", "http://h", "auth", fhMap("active", false), "feature", feature, "system", fhMap("fetch", fetch))));
    List<Object> out = new ArrayList<>();
    for (int i = 0; i < 2; i++) {
      out.add(operate(client));
      out.add(ask(client, answer.more().getOrDefault("status", 200)));
    }
    out.add(calls[0]);
    return out;
  }

  static List<Object> operate(ProjectNameSDK client) {
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    ctx.spec = new Spec(fhMap("base", "http://h", "prefix", "", "suffix", "", "path", "a",
        "method", "GET", "headers", fhMap(), "step", "s"));
    utility.makeRequest.apply(ctx);
    utility.makeResponse.apply(ctx);
    Result result = ctx.result;
    return Arrays.asList(result.ok, result.body, result.err == null ? null : fhErrCode(result.err));
  }

  static List<Object> ask(ProjectNameSDK client, Object status) {
    Map<String, Object> res = client.direct(fhMap("path", "b"));
    assertEquals(status, res.get("status"));
    Object err = res.get("err");
    return Arrays.asList(res.get("ok"), res.get("data"), err == null ? null : fhErrCode((RuntimeException) err));
  }

  @Test
  void anAnswerIsReadByItsJsonUnlessItSaysItHasNoBody() {
    for (Answer answer : answers()) {
      assertEquals(Arrays.asList(answer.operation(), answer.direct(), answer.operation(),
          answer.direct(), answer.calls()), readAnswer(answer, fhMap()), answer.name());
    }
  }

  @Test
  void anAnswerReadsTheSameThroughTheCache() {
    Assumptions.assumeTrue(fhHasFeature("cache"), "no cache in this SDK");
    for (Answer answer : answers()) {
      assertEquals(Arrays.asList(answer.operation(), answer.direct(), answer.operation(),
          answer.direct(), answer.cached()),
          readAnswer(answer, fhMap("cache", fhMap("active", true, "ttl", 10000))), answer.name());
    }
  }

  // --- a transform that is one path -------------------------------------------

  static Map<String, Object> plRecord() {
    return fhMap("id", "item0", "b", new ArrayList<>(Arrays.asList(1L, fhMap("x", null))), "a", 2.5);
  }

  static void plChange(Object record) {
    Map<String, Object> held = (Map<String, Object>) record;
    held.put("id", "changed");
    ((Map<String, Object>) ((List<Object>) held.get("b")).get(1)).put("x", "changed");
  }

  static final Map<String, String> SINGLE = Map.of("load", "GET", "create", "POST", "update", "PUT",
      "patch", "PATCH", "remove", "DELETE");

  // A client whose every operation takes the test's transform and answer. Its
  // hooks are the test's alone, so that no feature of the project takes a part.
  static final class Driven {
    final ProjectNameSDK client;
    final List<Object> sent = new ArrayList<>();
    Map<String, Object> asked;
    Context ctx;
    BiConsumer<Context, String> hook = (hooked, name) -> { };

    Driven(Object res, boolean clean) {
      this(res, clean, fhMap());
    }

    Driven(Object res, boolean clean, Map<String, Object> on) {
      Supplier<Map<String, Object>> off = () -> fhMap("active", false);
      Map<String, Object> feature = fhMap("retry", off.get(), "cache", off.get());
      feature.putAll(on);
      BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
        this.asked = fetchdef;
        this.sent.add(fetchdef.get("body"));
        return fhMap("status", 200, "statusText", "OK", "headers", fhMap(),
            "json", (Supplier<Object>) () -> fhMap("items", plRecord()));
      };
      this.client = new ProjectNameSDK(RunnerSupport.atPath(fhMap("base", "http://h", "auth", off.get(),
          "clean", fhMap("active", clean), "feature", feature, "system", fhMap("fetch", fetch))));
      this.client.getRootCtx().utility.featureHook = (hooked, name) -> {
        if ("PrePoint".equals(name)) {
          this.ctx = hooked;
          hooked.out.put("point", fhMap("method", SINGLE.get(hooked.op.name), "parts", List.of("a"),
              "params", List.of(), "args", fhMap(), "transform", fhMap("req", "`reqdata`", "res", res)));
        }
        this.hook.accept(hooked, name);
      };
    }

    // An operation of the first entity that has it, or null.
    Entity run(String op, Map<String, Object> arg, Map<String, Object> ctrl) {
      for (Entity ent : plEntities(this.client)) {
        this.ctx = null;
        try {
          this.call(ent, op, arg, ctrl);
        }
        catch (RuntimeException e) {
          if (null != this.ctx) {
            throw e;
          }
        }
        if (null != this.ctx) {
          return ent;
        }
      }
      return null;
    }

    void call(Entity ent, String op, Map<String, Object> arg, Map<String, Object> ctrl) {
      SdkEntity all = (SdkEntity) ent;
      switch (op) {
        case "load" -> all.load(arg, ctrl);
        case "create" -> all.create(arg, ctrl);
        case "update" -> all.update(arg, ctrl);
        case "patch" -> all.patch(arg, ctrl);
        default -> all.remove(arg, ctrl);
      }
    }
  }

  @Test
  public void onePath_anEntityHoldsTheValueItselfAndHandsOutCopies() {
    int ran = 0;
    for (String op : SINGLE.keySet()) {
      Driven run = new Driven("`body.items`", true);
      Entity ent = run.run(op, fhMap(), null);
      if (null == ent) {
        continue;
      }
      ran++;
      assertEquals(plRecord(), run.ctx.result.resdata, op);
      assertSame(((Map<String, Object>) run.ctx.result.body).get("items"), plHeld(ent, "data"),
          op + ": the record was copied");
      plChange(ent.data());
      assertEquals(plRecord(), ent.data(), op + ": a change to what data() gave reached the entity");
    }
    Assumptions.assumeTrue(0 < ran, "this SDK has no entity with a single-record operation");
  }

  @Test
  public void onePath_oneThatLeadsNowhereGivesNothingAndAMapIsShaped() {
    for (Object[] c : new Object[][] {{"`body.nope`", null}, {"`body.items.b.1.x`", null},
        {"`body.items.id`", "item0"},
        {fhMap("id", "`body.items.id`", "none", "`body.nope`"), fhMap("id", "item0")}}) {
      Driven run = new Driven(c[0], true);
      Assumptions.assumeTrue(null != run.run("load", null, null), "this SDK has no entity with a load");
      assertEquals(c[1], run.ctx.result.resdata, String.valueOf(c[0]));
    }
  }

  @Test
  public void onePath_aBodyIsACopyWhichAHookMayWriteInto() {
    Supplier<Map<String, Object>> made = () -> fhMap("name", "n",
        "list", new ArrayList<>(List.of(fhMap("n", 1.5))), "none", null);
    int ran = 0;
    for (String op : List.of("create", "update", "patch")) {
      Driven run = new Driven("`body.items`", true);
      Map<String, Object> data = made.get();
      if (null == run.run(op, data, null)) {
        continue;
      }
      ran++;
      run.hook = (hooked, name) -> {
        if ("PreRequest".equals(name)) {
          Map<String, Object> body = (Map<String, Object>) hooked.spec.body;
          body.put("name", "hook");
          ((Map<String, Object>) ((List<Object>) body.get("list")).get(0)).put("n", "hook");
        }
      };
      run.run(op, data, null);
      assertEquals(List.of("{\"name\":\"n\",\"list\":[{\"n\":1.5}],\"none\":null}",
          "{\"name\":\"hook\",\"list\":[{\"n\":\"hook\"}],\"none\":null}"), run.sent, op);
      assertEquals(made.get(), data, op + ": a hook changed the data of the caller");
    }
    Assumptions.assumeTrue(0 < ran, "this SDK has no entity with a create, an update or a patch");
  }

  @Test
  public void onePath_anExplainRecordHoldsDataOfItsOwnWithCleanOffToo() {
    for (boolean clean : new boolean[] {true, false}) {
      Map<String, Object> explain = fhMap();
      Entity ent = new Driven("`body.items`", clean).run("load", null, fhMap("explain", explain));
      Assumptions.assumeTrue(null != ent, "this SDK has no entity with a load");
      Object held = explain.get("result");
      Object body = held instanceof Result live ? live.body : ((Map<String, Object>) held).get("body");
      Object resdata = held instanceof Result live ? live.resdata : ((Map<String, Object>) held).get("resdata");
      for (Object record : List.of(((Map<String, Object>) body).get("items"), resdata)) {
        assertEquals(plRecord(), record, "clean " + clean);
        plChange(record);
      }
      assertEquals(plRecord(), ent.data(), "clean " + clean + ": a change to the record reached the entity");
    }
  }

  // --- a value that holds itself ----------------------------------------------

  static final String NONE = "this SDK has no such operation";

  static Map<String, Object> ring() {
    Map<String, Object> one = fhMap("list", List.of(1));
    one.put("self", one);
    return one;
  }

  // A value a number of levels deep, and how deep one is.
  static Object nested(int levels) {
    Object out = "end";
    for (int i = 0; i < levels; i++) {
      out = fhMap("in", out);
    }
    return out;
  }

  static int levels(Object val) {
    int out = 0;
    for (Object at = val; at instanceof Map<?, ?> held; at = held.get("in")) {
      out++;
    }
    return out;
  }

  static String noText(String at) {
    return noText(at + ".self", "a circular reference");
  }

  static String noForm(String at) {
    return "request_body_encode the value of \"" + at + "\" has no JSON form (a circular reference)";
  }

  // What a client says of an option it refuses, less its own name.
  static String refusedOption(Runnable make) {
    try {
      make.run();
      return "";
    }
    catch (SdkError err) {
      return err.code + err.getMessage().substring(err.getMessage().indexOf(':'));
    }
  }

  static String seeded(Object record) {
    return refusedOption(() -> ProjectNameSDK.testSDK(fhMap("entity", fhMap("thing", fhMap("a", record))), null));
  }

  static String circular(String path) {
    return "options_invalid: the " + path + ".self option is a circular reference";
  }

  // A client whose calls each take an id in their path.
  static Driven byId() {
    Driven driven = new Driven("`body.items`", true);
    driven.hook = (hooked, name) -> {
      if ("PrePoint".equals(name)) {
        Map<String, Object> point = (Map<String, Object>) hooked.out.get("point");
        point.put("parts", List.of("a", "{id}"));
        point.put("args", fhMap("params", List.of(fhMap("name", "id", "orig", "id", "reqd", true))));
      }
    };
    return driven;
  }

  // The same for each operation this SDK has, with the entity that has it.
  static void eachOperation(Function<Driven, BiConsumer<Entity, String>> look) {
    int ran = 0;
    for (String op : SINGLE.keySet()) {
      Driven driven = byId();
      Entity ent = driven.run(op, fhMap("id", "i1"), null);
      if (null != ent) {
        ran++;
        driven.sent.clear();
        look.apply(driven).accept(ent, op);
      }
    }
    Assumptions.assumeTrue(0 < ran, NONE);
  }

  @Test
  public void aValueThatHoldsItself_anEntityKeepsIt() {
    ProjectNameSDK client = ProjectNameSDK.testSDK();
    Entity ent = plAnEntity(client);
    Assumptions.assumeTrue(null != ent, "this SDK has no entity");
    Map<String, Object> given = ring();
    for (Function<Object[], Object> hold : List.<Function<Object[], Object>>of(ent::data, ent::match)) {
      Map<String, Object> handed = (Map<String, Object>) hold.apply(new Object[] {given});
      given.put("late", true);
      handed.put("mine", true);
      Map<String, Object> again = (Map<String, Object>) hold.apply(new Object[0]);
      given.remove("late");
      assertSame(handed, handed.get("self"));
      assertSame(again, again.get("self"));
      assertEquals(Set.of("list", "self"), again.keySet());
    }
    for (Entity made : plEntities(client, given)) {
      Map<String, Object> held = (Map<String, Object>) made.match();
      assertSame(held, held.get("self"), made.getName());
    }
  }

  @Test
  public void aValueThatHoldsItself_aCallThatWouldSendItIsRefusedByName() {
    eachOperation((driven) -> (ent, op) -> {
      String given = Set.of("create", "update", "patch").contains(op) ? noForm("more.self") : noText("more");
      Entity byData = ent.make();
      byData.data(fhMap("id", ring()));
      Entity byMatch = ent.make();
      byMatch.match(fhMap("id", ring()));
      Object[][] cases = {{"the call", given, ent, fhMap("id", "i1", "more", ring()), null},
          {"the path", noText("id"), ent, fhMap("id", ring()), null},
          {"ctrl", noText("x-a"), ent, fhMap("id", "i1"), fhMap("headers", fhMap("x-a", ring()))},
          {"the entity's data", noText("id"), byData, fhMap(), null},
          {"the entity's match", noText("id"), byMatch, fhMap(), null}};
      for (Object[] each : cases) {
        assertEquals(each[1], refusal(assertThrows(SdkError.class, () -> driven.call((Entity) each[2], op,
            (Map<String, Object>) each[3], (Map<String, Object>) each[4]))), op + ": " + each[0]);
      }
      assertEquals(List.of(), driven.sent, op);
    });
  }

  @Test
  public void aValueThatHoldsItself_aCallThatDoesNotSendItSucceeds() {
    eachOperation((driven) -> (ent, op) -> {
      ent.data(ring());
      ent.match(ring());
      driven.call(ent, op, fhMap("id", "i1"), null);
      assertEquals(1, driven.sent.size(), op);
    });
  }

  @Test
  public void aValueThatHoldsItself_whatIsWrittenOfItEnds() {
    eachOperation((driven) -> (ent, op) -> {
      Map<String, Object> explain = fhMap("mine", ring(), "all", linked());
      SdkError failed = assertThrows(SdkError.class, () -> driven.call(ent, op,
          fhMap("id", "i1", "more", linked()), fhMap("explain", explain)), op);
      ent.data(ring());
      List.of(failed.toMap(), explain, driven.ctx.toMap()).forEach((written) ->
          assertTrue(Struct.jsonify(written).contains("circular"), op));
      assertTrue(failed.toString().contains("circular"), op);
    });
  }

  @Test
  public void aValueThatHoldsItself_aRawRequestThatWouldSendItIsRefusedByName() {
    Driven driven = new Driven("`body.items`", true);
    for (Object[] each : new Object[][] {
        {noForm("self"), fhMap("path", "x", "method", "POST", "body", ring())},
        {noText("q"), fhMap("path", "x", "query", fhMap("q", ring()))},
        {noText("v"), fhMap("path", "x/{v}", "params", fhMap("v", ring()))},
        {noText("h"), fhMap("path", "x", "headers", fhMap("h", ring()))},
        {noText("h"), fhMap("path", "x", "ctrl", fhMap("headers", fhMap("h", ring())))}}) {
      Map<String, Object> args = (Map<String, Object>) each[1];
      assertEquals(each[0], refusal(driven.client.direct(args).get("err")));
      assertEquals(each[0], refusal(assertThrows(SdkError.class, () -> driven.client.prepare(args))));
    }
    assertEquals(noForm("variables.v.self"),
        refusal(driven.client.graphql("query($v: V) { a(v: $v) }", fhMap("v", ring()), null).get("err")));
    assertEquals(List.of(), driven.sent);
  }

  @Test
  public void aValueThatHoldsItself_anOptionIsRefusedByName() {
    String feature = Option.path("feature");
    List<Object[]> cases = new ArrayList<>(List.of(
        new Object[] {feature + ".mine.held", feature, fhMap("mine", fhMap("held", ring()))},
        new Object[] {feature + ".0.held", feature, List.of(fhMap("name", "mine", "held", ring()))}));
    Option.OPTION.values().forEach((entry) -> cases.add(new Object[] {entry.path(), entry.path(), ring()}));
    for (Object[] each : cases) {
      Map<String, Object> opts = fhMap();
      RunnerSupport.place(opts, (String) each[1], each[2]);
      assertEquals(circular((String) each[0]), refusedOption(() -> new ProjectNameSDK(opts)));
    }
  }

  @Test
  public void aValueThatHoldsItself_aSeedIsRefusedByName() {
    assertEquals(circular(Option.featurePath("test", "entity") + ".thing.a"), seeded(ring()));
  }

  @Test
  public void aValueThatHoldsItself_200LevelsWorkEverywhere() {
    Map<String, Object> given = fhMap("id", "i1", "deep", nested(200));
    assertEquals("", seeded(given));
    Driven driven = new Driven("`body.items`", true);
    for (Entity ent : plEntities(driven.client, given)) {
      for (Object held : List.of(ent.match(), ent.match(given), ent.data(given))) {
        assertEquals(200, levels(((Map<String, Object>) held).get("deep")), ent.getName());
      }
    }
    Assumptions.assumeTrue(null != driven.run("create", given, null), NONE);
    assertEquals(201, String.valueOf(driven.sent.get(0)).split("\\{\"in\":").length);
  }

  // The cache then needs no reading of its own for a miss.
  @Test
  public void anAnswerOfTheSdksOwnTransportHoldsWhatItReadOfItsText() {
    for (String text : List.of("{\"id\":\"item0\"}", "")) {
      Object answer = served(reply(200, "application/json", text), (base) -> {
        ProjectNameSDK client = live(fhMap("feature", fhMap("cache", fhMap("active", false))));
        Utility utility = client.getUtility();
        return utility.fetcher.fetch(plCtx(client, utility, null), base, fhMap("method", "GET"));
      });
      Map<String, Object> res = (Map<String, Object>) answer;
      assertTrue(Media.TextJson.unread(res), "the text is to be read again");
      assertEquals(text.isEmpty() ? null : fhMap("id", "item0"), ((Supplier<Object>) res.get("json")).get());
      assertFalse(Media.TextJson.unread(res), "a value that was taken may have changed");
    }
  }

  // --- event stream ---------------------------------------------------------

  static final String STREAM = "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n";
  static final String EVENTS = "text/event-stream";

  static HttpHandler reply(int status, String type, String text) {
    return (exchange) -> {
      byte[] body = text.getBytes(StandardCharsets.UTF_8);
      exchange.getRequestBody().readAllBytes();
      exchange.getResponseHeaders().set("content-type", type);
      exchange.sendResponseHeaders(status, 0 == body.length ? -1 : body.length);
      exchange.getResponseBody().write(body);
      exchange.close();
    };
  }

  // What the call gives, handed the base URL of a server that answers so.
  static <T> T served(HttpHandler answer, Function<String, T> call) {
    HttpServer server;
    try {
      server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    }
    catch (IOException e) {
      throw new UncheckedIOException(e);
    }
    ExecutorService handlers = Executors.newCachedThreadPool();
    server.setExecutor(handlers);
    server.createContext("/", answer);
    server.start();
    try {
      return call.apply("http://127.0.0.1:" + server.getAddress().getPort());
    }
    finally {
      server.stop(0);
      handlers.shutdownNow();
    }
  }

  static ProjectNameSDK live(Map<String, Object> sdkopts) {
    Map<String, Object> opts = fhMap("base", "http://h", "auth", fhMap("active", false));
    opts.putAll(sdkopts);
    return new ProjectNameSDK(RunnerSupport.atPath(opts));
  }

  // One operation through the pipeline's own steps and the SDK's own transport.
  static Context answered(String opname, Map<String, Object> sdkopts, HttpHandler answer) {
    ProjectNameSDK client = live(sdkopts);
    Utility utility = client.getUtility();
    Context ctx = plCtx(client, utility, null);
    ctx.op = new JAVAPACKAGE.core.Operation(fhMap("name", opname));
    ctx.point = fhMap("response", fhMap("kind", "json", "media", "application/json"),
        "transform", fhMap("res", "`body.item`"));
    served(answer, (base) -> {
      ctx.spec = new Spec(fhMap("base", base, "path", "thing", "method", "POST",
          "headers", fhMap(), "step", "s"));
      utility.makeRequest.apply(ctx);
      utility.makeResponse.apply(ctx);
      return utility.makeResult.apply(ctx);
    });
    return ctx;
  }

  @Test
  public void eventStream_itsTextIsTheRecordWhichNoResponseTransformReads() {
    for (String opname : List.of("load", "create", "update", "patch", "remove")) {
      Result result = answered(opname, fhMap(), reply(200, EVENTS, STREAM)).result;
      assertTrue(result.ok, opname + ": " + result.err);
      assertEquals(STREAM, result.text, opname);
      assertEquals(fhMap("$body", STREAM), result.resdata, opname);
    }
  }

  @Test
  public void eventStream_itsTypeCountsInAnyCaseAndWithParameters() {
    for (String type : List.of(EVENTS + "; charset=utf-8", "TEXT/Event-Stream", EVENTS + ";x=y")) {
      assertEquals(fhMap("$body", STREAM),
          answered("create", fhMap(), reply(200, type, STREAM)).result.resdata, type);
    }
  }

  @Test
  public void eventStream_anEmptyOneIsAnEmptyTextAndA204HasNone() {
    Result result = answered("load", fhMap(), reply(200, EVENTS, "")).result;
    assertTrue(result.ok);
    assertEquals(fhMap("$body", ""), result.resdata);
    result = answered("load", fhMap(), reply(204, EVENTS, "")).result;
    assertTrue(result.ok);
    assertEquals(null, result.resdata);
  }

  // A server may send plain JSON under this type, which has always given its record.
  @Test
  public void eventStream_aBodyThatIsOneJsonValueIsItsRecordNotAText() {
    assertEquals(fhMap("id", "e1"), answered("load", fhMap(),
        reply(200, EVENTS, "{\"item\": {\"id\": \"e1\"}}")).result.resdata);
  }

  @Test
  public void eventStream_aStreamATransportOfTheCallersHandsOverIsReadOnce() {
    for (Object[] c : new Object[][] {{STREAM, fhMap("$body", STREAM)},
        {"{\"item\": {\"id\": \"e1\"}}", fhMap("id", "e1")}}) {
      BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
        InputStream body = new ByteArrayInputStream(((String) c[0]).getBytes(StandardCharsets.UTF_8));
        Supplier<Object> json = () -> {
          try {
            return Json.parse(new String(body.readAllBytes(), StandardCharsets.UTF_8));
          }
          catch (IOException e) {
            throw new UncheckedIOException(e);
          }
        };
        return fhMap("status", 200, "headers", fhMap("content-type", EVENTS), "body", body,
            "json", json);
      };
      Result result = answered("load", fhMap("system", fhMap("fetch", fetch)),
          reply(500, "text/html", "")).result;
      assertTrue(result.ok, String.valueOf(result.err));
      assertEquals(c[0], result.text);
      assertEquals(c[1], result.resdata);
    }
  }

  @Test
  public void eventStream_onlyAJsonFailureOfATransportFallsBackToTheText() {
    for (Object[] c : new Object[][] {{new IllegalArgumentException("json: unexpected d"), ""},
        {new UncheckedIOException(new IOException("reset")), "response_body_read"},
        {new SdkError("caller_refused", "refused", null), "caller_refused"}}) {
      Supplier<Object> json = () -> {
        throw (RuntimeException) c[0];
      };
      BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> fhMap("status", 200,
          "headers", fhMap("content-type", EVENTS), "body", STREAM, "json", json);
      Result result = answered("create", fhMap("system", fhMap("fetch", fetch)),
          reply(500, "text/html", "")).result;
      assertEquals(c[1], fhErrCode(result.err));
      assertEquals("".equals(c[1]) ? fhMap("$body", STREAM) : null, result.resdata);
    }
  }

  @Test
  public void eventStream_aListAnotherTypeAndAFailedStatusKeepTheirErrors() {
    for (Object[] c : new Object[][] {{"list", 200, EVENTS, "response_content_type"},
        {"load", 200, "text/html", "response_content_type"},
        {"load", 200, "text/plain", "response_content_type"},
        {"load", 401, EVENTS, "request_status"}}) {
      Result result = answered((String) c[0], fhMap(), reply((int) c[1], (String) c[2], STREAM)).result;
      assertFalse(result.ok, String.valueOf(c[2]));
      assertEquals(c[3], fhErrCode(result.err));
      assertTrue(result.err.getMessage().contains("body: event: ping"), result.err.getMessage());
    }
  }

  // The second goes on for seconds, so a client that reads it whole waits for its end.
  @Test
  public void eventStream_itIsHeldToLimitBufferAndOnePastItIsLetGo() {
    Map<String, Object> bound = fhMap("limit", fhMap("buffer", 64));
    assertEquals(fhMap("$body", "x".repeat(64)),
        answered("load", bound, reply(200, EVENTS, "x".repeat(64))).result.resdata);

    AtomicBoolean whole = new AtomicBoolean();
    Result result = answered("load", bound, (exchange) -> {
      exchange.getResponseHeaders().set("content-type", EVENTS);
      exchange.sendResponseHeaders(200, 0);
      for (int i = 0; i < 500; i++) {
        exchange.getResponseBody().write(STREAM.getBytes(StandardCharsets.UTF_8));
        exchange.getResponseBody().flush();
        LockSupport.parkNanos(20_000_000);
      }
      whole.set(true);
      exchange.close();
    }).result;
    assertEquals("response_too_large", fhErrCode(result.err));
    assertFalse(whole.get(), "the stream was read whole");
  }

  @Test
  public void eventStream_aCleanedCopyMasksASecretInItAndCallsItNoFile() {
    String secret = "PIPELINE-STREAM-a1b2c3d4e5f6";
    Context ctx = answered("load", fhMap("clean", fhMap("values", List.of(secret), "mask", "[redacted]")),
        reply(200, EVENTS, "data: " + secret + "\n\n"));
    assertEquals(fhMap("$body", "data: [redacted]\n\n"), ctx.utility.clean.apply(ctx, ctx.result.body));
  }

  @Test
  public void eventStream_directAnswersItsTextAsTheData() {
    Function<HttpHandler, Map<String, Object>> direct = (answer) -> served(answer,
        (base) -> live(fhMap("base", base)).direct(
            fhMap("method", "POST", "path", "thing", "body", fhMap("stream", true))));
    for (String text : List.of(STREAM, "")) {
      Map<String, Object> res = direct.apply(reply(200, EVENTS + "; charset=utf-8", text));
      assertEquals(true, res.get("ok"));
      assertEquals(text, res.get("data"));
      assertEquals(text, res.get("text"));
      assertFalse(res.containsKey("err"));
    }
    assertEquals(fhMap("id", "e1"),
        direct.apply(reply(200, EVENTS, "{\"id\": \"e1\"}")).get("data"));
    for (Object[] c : new Object[][] {{200, "text/html", "response_content_type"},
        {401, EVENTS, "request_status"}}) {
      Map<String, Object> res = direct.apply(reply((int) c[0], (String) c[1], STREAM));
      assertEquals(false, res.get("ok"));
      SdkError err = (SdkError) res.get("err");
      assertEquals(List.of(c[2], c[0]), List.of(err.code, err.status));
    }
  }

  @Test
  public void graphql_aFailedRequestGivesTheCodeOfTheKindItsServerNames() {
    Object[][] kinds = {
        {fhMap("type", "NOT_FOUND", "message", "No such thing"), "request_notfound", true},
        {fhMap("extensions", fhMap("code", "THROTTLED"), "message", "Too fast"), "request_ratelimit", false},
        {fhMap("message", "No kind"), "request_graphql", false}};
    for (Object[] c : kinds) {
      Map<String, Object> first = (Map<String, Object>) c[0];
      String answer = Struct.jsonify(fhMap("data", null, "errors", List.of(first)));
      Map<String, Object> res = served(reply(200, "application/json", answer),
          (base) -> live(fhMap("base", base)).graphql("query { a }", null, null));
      SdkError err = (SdkError) res.get("err");
      assertEquals(List.of(false, c[1], 200, c[2], "ProjectNameSDK: graphql: " + first.get("message")),
          List.of(res.get("ok"), err.code, err.status, err.notFound(), err.getMessage()));
    }
  }

  // --- an answer that breaks off --------------------------------------------

  // How a connection ends: the headers that say where the body ends, what is
  // sent of it, and whether that is all.
  record Ending(String more, byte[] sent, boolean whole) {}

  static byte[] half(byte[] data) {
    return Arrays.copyOf(data, data.length / 2);
  }

  static byte[] joined(byte[]... parts) {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    for (byte[] part : parts) {
      out.writeBytes(part);
    }
    return out.toByteArray();
  }

  static byte[] chunk(byte[] data) {
    return joined((Integer.toHexString(data.length) + "\r\n").getBytes(StandardCharsets.UTF_8), data,
        "\r\n".getBytes(StandardCharsets.UTF_8));
  }

  static byte[] packed(byte[] data, boolean gzip) {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    try (OutputStream pack = gzip ? new GZIPOutputStream(out) : new DeflaterOutputStream(out)) {
      pack.write(data);
    }
    catch (IOException e) {
      throw new UncheckedIOException(e);
    }
    return out.toByteArray();
  }

  static Map<String, Ending> endings(String text) {
    byte[] data = text.getBytes(StandardCharsets.UTF_8);
    String length = "Content-Length: " + data.length;
    String chunked = "Transfer-Encoding: chunked";
    String gzip = "Content-Encoding: gzip";
    String deflate = "Content-Encoding: deflate";
    Map<String, Ending> out = new LinkedHashMap<>();
    out.put("at its length", new Ending(length, data, true));
    out.put("at its last chunk", new Ending(chunked,
        joined(chunk(data), "0\r\n\r\n".getBytes(StandardCharsets.UTF_8)), true));
    out.put("with its gzip data", new Ending(gzip, packed(data, true), true));
    out.put("with its deflate data", new Ending(deflate, packed(data, false), true));
    out.put("short of its length", new Ending(length, half(data), false));
    out.put("between two chunks", new Ending(chunked, chunk(data), false));
    out.put("inside a chunk", new Ending(chunked, half(chunk(data)), false));
    out.put("inside its gzip data", new Ending(gzip, half(packed(data, true)), false));
    out.put("inside its deflate data", new Ending(deflate, half(packed(data, false)), false));
    return out;
  }

  // What the call gives, handed the base URL of a server that answers so and
  // closes.
  static <T> T cutOff(String type, Ending ending, Function<String, T> call) {
    try (ServerSocket server = new ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))) {
      Thread answering = new Thread(() -> {
        while (true) {
          try (Socket socket = server.accept()) {
            InputStream in = socket.getInputStream();
            String head = "";
            while (!head.endsWith("\r\n\r\n")) {
              head += (char) in.read();
            }
            socket.getOutputStream().write(joined(("HTTP/1.1 200 OK\r\nContent-Type: " + type + "\r\nX-Asked: "
                + head.split(" ")[0] + "\r\n"
                + ending.more() + "\r\nConnection: close\r\n\r\n").getBytes(StandardCharsets.UTF_8), ending.sent()));
          }
          catch (IOException e) {
            return;
          }
        }
      });
      answering.setDaemon(true);
      answering.start();
      return call.apply("http://127.0.0.1:" + server.getLocalPort());
    }
    catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }

  @Test
  public void anAnswerThatBreaksOffIsAnError() {
    String lines = "data: one\n\n".repeat(40);
    String title = "one ".repeat(100);
    Object[][] kinds = {
        {"application/json", "{\"id\": \"mock01\", \"title\": \"" + title + "\"}", fhMap("kind", "json"),
            fhMap("id", "mock01", "title", title)},
        {EVENTS, lines, fhMap("kind", "json"), fhMap("$body", lines)},
        {"text/csv", lines, fhMap("kind", "raw", "media", "text/csv"), fhMap("$body", lines)}};
    for (Object[] kind : kinds) {
      String type = (String) kind[0];
      endings((String) kind[1]).forEach((form, ending) -> {
        String at = type + " that ends " + form;
        Function<String, ProjectNameSDK> client = (base) -> live(fhMap("base", base, "feature",
            fhMap("retry", fhMap("active", false), "cache", fhMap("active", false))));
        Result result = cutOff(type, ending, (base) -> {
          ProjectNameSDK sdk = client.apply(base);
          Utility utility = sdk.getUtility();
          // Only an SDK with an operation that answers a text carries its reader.
          if ("text/csv".equals(type) && utility.codec.get("raw") == null) {
            return null;
          }
          Context ctx = plCtx(sdk, utility, null);
          ctx.point = fhMap("response", kind[2]);
          ctx.spec = new Spec(fhMap("base", base, "path", "a", "method", "GET", "headers", fhMap(), "step", "s"));
          utility.makeRequest.apply(ctx);
          try {
            utility.makeResponse.apply(ctx);
          }
          catch (SdkError e) {
            ctx.result.err = e;
          }
          return ctx.result;
        });
        if (result == null) {
          return;
        }
        assertEquals(ending.whole(), result.ok, at + ": " + result.err);
        assertEquals(ending.whole(), result.err == null, at);
        if (ending.whole()) {
          assertEquals(kind[3], result.body, at);
          return;
        }
        Map<String, Object> res = cutOff(type, ending, (base) -> client.apply(base).direct(fhMap("path", "a")));
        assertEquals(false, res.get("ok"), at);
        assertNotNull(res.get("err"), at);
      });
    }
  }

  // A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
  @Test
  public void aDirectRequestGoesOutUnderItsOwnMethod() {
    List<Object> methods = List.of("HEAD", "OPTIONS", "PURGE");
    BiFunction<String, Object, Map<String, Object>> ask = (base, method) -> live(fhMap("base", base,
        "allow", fhMap("method", methods), "feature", fhMap("retry", fhMap("active", false),
        "cache", fhMap("active", false)))).direct(fhMap("path", "a", "method", method));
    for (Object method : methods) {
      String body = "HEAD".equals(method) ? "" : "{\"id\":\"e1\"}";
      Map<String, Object> res = cutOff("application/json",
          new Ending("Content-Length: 11", body.getBytes(StandardCharsets.UTF_8), true), (base) -> ask.apply(base, method));
      assertEquals(Arrays.asList(true, 200, method, body.isEmpty() ? null : fhMap("id", "e1")),
          Arrays.asList(res.get("ok"), res.get("status"), Struct.getprop(res.get("headers"), "x-asked"), res.get("data")),
          method + ": " + res.get("err"));
    }
    Map<String, Object> res = ask.apply("http://127.0.0.1", "TRACE");
    SdkError err = (SdkError) res.get("err");
    assertEquals(Arrays.asList(false, "spec_method_allow"), Arrays.asList(res.get("ok"), err.code));
    assertTrue(err.getMessage().contains("\"HEAD,OPTIONS,PURGE\""), err.getMessage());
  }

  // As a supplied transport's body may.
  @Test
  public void aTextWhoseReadFailsIsAFailedReadOrACancelledCall() {
    IOException cut = new IOException("the connection is gone");
    for (boolean cancel : new boolean[] {false, true}) {
      ProjectNameSDK client = live(fhMap());
      CompletableFuture<Object> signal = new CompletableFuture<>();
      Context ctx = plCtx(client, client.getUtility(), fhMap("signal", signal));
      InputStream body = new InputStream() {
        @Override
        public int read() throws IOException {
          if (cancel) {
            signal.cancel(true);
          }
          throw cut;
        }
      };
      SdkError err = assertThrows(SdkError.class, () -> JAVAPACKAGE.utility.ResultBody.readText(ctx,
          new Response(fhMap("status", 200, "headers", fhMap(), "body", body))));
      assertEquals(cancel ? "request_aborted" : "response_body_read", fhErrCode(err));
      assertEquals(cancel ? null : cut, err.getCause() == null ? null : err.getCause().getCause());
    }
  }
}
