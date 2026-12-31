package JAVAPACKAGE.sdktest;

// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a local listener that decodes what arrives. The
// cases come from the client's own config, so no case names an entity.

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;

import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;

@SuppressWarnings({"unchecked"})
public class CodecTest {

  private static final String HANDLE = "JAVAPACKAGE.utility.codec.HandleCodec";

  private static final List<String> WRITES = List.of("create", "update", "patch");

  private record Answer(int status, String type, byte[] body) {}

  private record Arrived(String method, String url, String type, byte[] body) {}

  /** One expected item: a text value, or a file part. */
  private record Expect(String name, String value, String file, String filename, String type) {}

  @FunctionalInterface
  private interface Run {
    void run(ProjectNameSDK client) throws Exception;
  }

  private record Case(String name, Run run) {}

  private static HttpServer server;
  private static String base = "";
  private static volatile Answer answer = new Answer(200, "application/json", new byte[0]);
  private static final List<Arrived> arrivals = new ArrayList<>();
  private static int ran = 0;
  private static int failed = 0;

  private static final ProjectNameSDK PROBE =
      new ProjectNameSDK(RunnerSupport.atPath(offline("http://127.0.0.1:1")));

  // A client that sends no credential, as nothing here is the API's.
  private static Map<String, Object> offline(String base) {
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("base", base);
    opts.put("auth", new LinkedHashMap<>(Map.of("active", false)));
    return opts;
  }

  private static Map<String, Object> config() {
    return PROBE.getRootCtx().config;
  }

  // An upload session entity: its raw append is its driver's, not a slot.
  private static boolean isSession(Method accessor) {
    try {
      return accessor.invoke(PROBE, new Object[] {null})
          instanceof JAVAPACKAGE.core.BinaryDelegate.SessionEntity;
    }
    catch (ReflectiveOperationException | RuntimeException e) {
      return false;
    }
  }

  // Entity name to the client method that builds one.
  private static Map<String, Method> accessors() {
    Map<String, Method> out = new TreeMap<>();
    for (Method m : ProjectNameSDK.class.getMethods()) {
      if (1 != m.getParameterCount() || !Map.class.isAssignableFrom(m.getParameterTypes()[0])
          || !Entity.class.isAssignableFrom(m.getReturnType())) {
        continue;
      }
      try {
        Entity ent = (Entity) m.invoke(PROBE, new Object[] {null});
        Map<String, Object> entities = (Map<String, Object>) config().get("entity");
        if (ent != null && entities != null && entities.containsKey(ent.getName())) {
          out.put(ent.getName(), m);
        }
      }
      catch (ReflectiveOperationException | RuntimeException e) {
        continue;
      }
    }
    return out;
  }

  // Headers that state a transfer's length, range or condition. A value of a
  // test's own there would spoil it, so a point that requires one goes without.
  private static final List<String> TRANSFER_HEADERS = List.of("accept-encoding",
      "content-length", "if-match", "if-none-match", "if-range", "range");

  // The match and data a call on the point needs: its path parameters and the
  // fields its selector requires.
  private static Map<String, Object> params(Map<String, Object> point) {
    Map<String, Object> out = new LinkedHashMap<>();
    Object parts = point.get("parts");
    if (parts instanceof List) {
      for (Object part : (List<Object>) parts) {
        Matcher m = Pattern.compile("^\\{(.+)\\}$").matcher(String.valueOf(part));
        if (m.matches()) {
          out.put(m.group(1), "p1");
        }
      }
    }
    Object select = point.get("select");
    Object exist = select instanceof Map ? ((Map<String, Object>) select).get("exist") : null;
    for (Object key : exist instanceof List ? (List<Object>) exist : List.of()) {
      out.putIfAbsent(String.valueOf(key), "p1");
    }
    Object args = point.get("args");
    Object headers = args instanceof Map ? ((Map<String, Object>) args).get("header") : null;
    for (Object one : headers instanceof List ? (List<Object>) headers : List.of()) {
      Map<String, Object> arg = (Map<String, Object>) one;
      Object wire = arg.get("orig") == null ? arg.get("name") : arg.get("orig");
      if (TRANSFER_HEADERS.contains(String.valueOf(wire).toLowerCase(Locale.ROOT))) {
        out.remove(String.valueOf(arg.get("name")));
      }
    }
    return out;
  }

  // The label of each endpoint left out, by the line that names it.
  private static final Map<String, String> LEFT = new TreeMap<>();

  private static String labelOf(String ename, String opname, Map<String, Object> point) {
    return ename + "." + opname + (action(point) == null ? "" : ":" + action(point));
  }

  private static boolean isCoded(Object side) {
    return List.of("form", "multipart", "raw").contains(kind(side));
  }

  // Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
  // sends the body of a write and reads the answer of a load.
  private static Map<String, Boolean> coded() {
    Map<String, Boolean> out = new TreeMap<>();
    Object entities = config().get("entity");
    for (Map.Entry<String, Object> ee : (entities instanceof Map
        ? (Map<String, Object>) entities : Map.<String, Object>of()).entrySet()) {
      Object ops = ((Map<String, Object>) ee.getValue()).get("op");
      for (Map.Entry<String, Object> oe : (ops instanceof Map
          ? (Map<String, Object>) ops : Map.<String, Object>of()).entrySet()) {
        String opname = oe.getKey();
        Object points = ((Map<String, Object>) oe.getValue()).get("points");
        for (Object one : points instanceof List ? (List<Object>) points : List.of()) {
          Map<String, Object> point = (Map<String, Object>) one;
          boolean sends = isCoded(point.get("body"));
          boolean answers = isCoded(point.get("response"));
          if (sends || answers) {
            out.merge(labelOf(ee.getKey(), opname, point),
                (sends && WRITES.contains(opname)) || (answers && "load".equals(opname)),
                Boolean::logicalOr);
          }
        }
      }
    }
    return out;
  }

  // An operation's endpoints that a call reaches without a transfer header, for which the
  // suite has no value: another one is left out, by name. A call reaches its operation's
  // only endpoint, and the only one without an action, whatever it lacks.
  private static List<Map<String, Object>> reachable(String ename, Map<String, Object> ops,
      String opname) {
    Object points = ((Map<String, Object>) ops.getOrDefault(opname, Map.of())).get("points");
    List<Map<String, Object>> all = points instanceof List
        ? (List<Map<String, Object>>) points : List.of();
    long unnamed = all.stream().filter((point) -> action(point) == null).count();
    List<Map<String, Object>> out = new ArrayList<>();
    for (Map<String, Object> point : all) {
      long rivals = action(point) == null ? unnamed : all.size();
      String header = 1 < rivals ? transferHeader(point) : null;
      if (header == null) {
        out.add(point);
      }
      else if (isCoded(point.get("body")) || isCoded(point.get("response"))) {
        String label = labelOf(ename, opname, point);
        LEFT.put("codec: " + label + " left out, its endpoint requires " + header, label);
      }
    }
    return out;
  }

  private static String kind(Object side) {
    return side instanceof Map ? String.valueOf(((Map<String, Object>) side).get("kind")) : "";
  }

  // The first transfer header the point's selector requires.
  private static String transferHeader(Map<String, Object> point) {
    Object select = point.get("select");
    Object exist = select instanceof Map ? ((Map<String, Object>) select).get("exist") : null;
    Object args = point.get("args");
    Object headers = args instanceof Map ? ((Map<String, Object>) args).get("header") : null;
    for (Object one : headers instanceof List ? (List<Object>) headers : List.of()) {
      Map<String, Object> arg = (Map<String, Object>) one;
      String wire = String.valueOf(arg.get("orig") == null ? arg.get("name") : arg.get("orig"));
      if (exist instanceof List && ((List<Object>) exist).contains(arg.get("name"))
          && TRANSFER_HEADERS.contains(wire.toLowerCase(Locale.ROOT))) {
        return wire;
      }
    }
    return null;
  }

  private static boolean rawBinary(Object part) {
    return part instanceof Map && "raw".equals(((Map<String, Object>) part).get("kind"))
        && Boolean.TRUE.equals(((Map<String, Object>) part).get("binary"));
  }

  // An entity's slots as the generator defines them, each to the ops that read
  // and write it: a raw binary load reads one, a raw binary create, update or
  // patch writes one, and an unnamed write is a slot only beside an unnamed read.
  private static Map<String, List<String>> slots(Map<String, Object> ops) {
    Map<String, List<String>> out = new TreeMap<>();
    Object loads = ops.get("load") instanceof Map
        ? ((Map<String, Object>) ops.get("load")).get("points") : null;
    for (Object p : loads instanceof List ? (List<Object>) loads : List.of()) {
      if (rawBinary(((Map<String, Object>) p).get("response"))) {
        String name = action((Map<String, Object>) p) == null ? "" : action((Map<String, Object>) p);
        out.computeIfAbsent(name, (k) -> new ArrayList<>(List.of("", ""))).set(0, "load");
      }
    }
    for (String opname : List.of("update", "patch", "create")) {
      Object pts = ops.get(opname) instanceof Map
          ? ((Map<String, Object>) ops.get(opname)).get("points") : null;
      for (Object p : pts instanceof List ? (List<Object>) pts : List.of()) {
        String name = action((Map<String, Object>) p) == null ? "" : action((Map<String, Object>) p);
        if (!rawBinary(((Map<String, Object>) p).get("body"))
            || ("".equals(name) && !out.containsKey(""))) {
          continue;
        }
        List<String> slot = out.computeIfAbsent(name, (k) -> new ArrayList<>(List.of("", "")));
        if ("".equals(slot.get(1))) {
          slot.set(1, opname);
        }
      }
    }
    return out;
  }

  private static boolean writesSlot(Map<String, Object> ops, String opname,
      Map<String, Object> point) {
    List<String> slot = slots(ops).get(action(point) == null ? "" : action(point));
    return slot != null && opname.equals(slot.get(1)) && rawBinary(point.get("body"));
  }

  private static String action(Map<String, Object> point) {
    Object select = point.get("select");
    Object act = select instanceof Map ? ((Map<String, Object>) select).get("$action") : null;
    return act instanceof String ? (String) act : null;
  }

  private static Map<String, Object> select(Map<String, Object> point) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (action(point) != null) {
      out.put("$action", action(point));
    }
    return out;
  }

  private static byte[] content(String name) {
    return ("file:" + name + "\u0000ÿ\r\n--").getBytes(StandardCharsets.ISO_8859_1);
  }

  private static String latin1(byte[] bytes) {
    return new String(bytes, StandardCharsets.ISO_8859_1);
  }

  private static String utf8AsLatin1(String text) {
    return latin1(text.getBytes(StandardCharsets.UTF_8));
  }

  private static Object call(Object target, String method, Class<?>[] types, Object... args)
      throws Exception {
    try {
      return target.getClass().getMethod(method, types).invoke(target, args);
    }
    catch (InvocationTargetException e) {
      throw e.getCause() instanceof Exception ? (Exception) e.getCause() : e;
    }
  }

  private static Object handle(Object ent, String slot) throws Exception {
    return null == slot ? call(ent, "binary", new Class<?>[] {})
        : call(ent, "binary", new Class<?>[] {String.class}, slot);
  }

  // The data a form or multipart point is sent, and the items it must arrive as.
  private static List<Expect> plan(ProjectNameSDK client, Map<String, Object> body,
      Map<String, Object> data) {
    boolean form = "form".equals(body.get("kind"));
    List<Expect> expect = new ArrayList<>();
    Object fields = body.get("fields");
    for (Object f : fields instanceof List ? (List<Object>) fields : List.of()) {
      Map<String, Object> field = (Map<String, Object>) f;
      String name = String.valueOf(field.get("name"));
      Object media = field.get("media");
      if (Boolean.TRUE.equals(field.get("binary"))) {
        String type = form ? null
            : media instanceof String ? (String) media : "application/octet-stream";
        data.put(name, client.binary.bytes(content(name), "/local/dir/" + name + ".bin", type));
        expect.add(form ? new Expect(name, latin1(content(name)), null, null, null)
            : new Expect(name, null, latin1(content(name)),
                name.substring(Math.max(name.lastIndexOf('/'), name.lastIndexOf('\\')) + 1) + ".bin", type));
      }
      else if ("deepObject".equals(field.get("style"))) {
        boolean list = Boolean.TRUE.equals(field.get("list"));
        data.put(name, list ? List.of("a", "b c")
            : new TreeMap<>(Map.of("a", "b c", "d", List.of(Map.of("e", List.of("f"))))));
        expect.add(new Expect(name + (list ? "[]" : "[a]"), list ? "a" : "b c", null, null, null));
        expect.add(new Expect(name + (list ? "[]" : "[d][0][e][]"), list ? "b c" : "f", null, null, null));
      }
      else if (Boolean.TRUE.equals(field.get("list"))) {
        data.put(name, List.of("a", "b c"));
        expect.add(new Expect(name, "a", null, null, null));
        expect.add(new Expect(name, "b c", null, null, null));
      }
      else if (field.get("join") instanceof String) {
        data.put(name, List.of("a", "b"));
        expect.add(new Expect(name, "a" + field.get("join") + "b", null, null, null));
      }
      else {
        data.put(name, "v\"" + name + "\r\n");
        expect.add(new Expect(name, utf8AsLatin1("v\"" + name + "\r\n"), null, null, null));
      }
    }
    return expect;
  }

  private static List<Expect> multipart(Arrived arrived) {
    Matcher bm = Pattern.compile("boundary=([^;]+)").matcher(arrived.type());
    assertTrue(bm.find(), "no boundary in " + arrived.type());
    String boundary = bm.group(1);
    String text = latin1(arrived.body());
    assertTrue(text.endsWith("--" + boundary + "--\r\n"), "the body does not close");
    String[] chunks = text.split(Pattern.quote("--" + boundary), -1);
    Pattern disp = Pattern.compile(
        "^Content-Disposition: form-data; name=\"([^\"]*)\"(?:; filename=\"([^\"]*)\")?$",
        Pattern.MULTILINE);
    Pattern ctype = Pattern.compile("^Content-Type: (.*)$", Pattern.MULTILINE);
    List<Expect> parts = new ArrayList<>();
    for (int i = 1; i < chunks.length - 1; i++) {
      String chunk = chunks[i];
      int at = chunk.indexOf("\r\n\r\n");
      String head = chunk.substring(2, at);
      String body = chunk.substring(at + 4, chunk.length() - 2);
      Matcher dm = disp.matcher(head);
      assertTrue(dm.find(), "a part without a disposition: " + head);
      Matcher cm = ctype.matcher(head);
      String type = cm.find() ? cm.group(1) : null;
      parts.add(null == dm.group(2) ? new Expect(dm.group(1), body, null, null, null)
          : new Expect(dm.group(1), null, body, dm.group(2), type));
    }
    return parts;
  }

  // Form pairs, each value its bytes as latin1.
  private static List<Expect> form(Arrived arrived) {
    List<Expect> out = new ArrayList<>();
    String text = latin1(arrived.body());
    if (text.isEmpty()) {
      return out;
    }
    for (String pair : text.split("&")) {
      String[] kv = pair.split("=", 2);
      out.add(new Expect(unescape(kv[0]), unescape(kv.length < 2 ? "" : kv[1]),
          null, null, null));
    }
    return out;
  }

  private static String unescape(String text) {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    for (int i = 0; i < text.length(); i++) {
      char c = text.charAt(i);
      if ('+' == c) {
        out.write(' ');
      }
      else if ('%' == c) {
        out.write(Integer.parseInt(text.substring(i + 1, i + 3), 16));
        i += 2;
      }
      else {
        out.write(c);
      }
    }
    return latin1(out.toByteArray());
  }

  private static List<Expect> only(List<Expect> got, List<Expect> expect) {
    List<Expect> out = new ArrayList<>();
    for (Expect g : got) {
      if (expect.stream().anyMatch((e) -> e.name().equals(g.name()))) {
        out.add(g);
      }
    }
    return out;
  }

  private static Arrived arrived() {
    synchronized (arrivals) {
      assertFalse(arrivals.isEmpty(), "nothing arrived");
      return arrivals.get(arrivals.size() - 1);
    }
  }

  private static void answer(int status, String type, byte[] body) {
    answer = new Answer(status, type, body);
  }

  private static byte[] json() {
    return "{\"id\":\"p1\"}".getBytes(StandardCharsets.UTF_8);
  }

  private static List<Case> cases() {
    List<Case> out = new ArrayList<>();
    Map<String, Method> acc = accessors();
    Map<String, Object> entities = (Map<String, Object>) config().get("entity");

    for (Map.Entry<String, Method> ae : acc.entrySet()) {
      String ename = ae.getKey();
      Method accessor = ae.getValue();
      Object opsraw = ((Map<String, Object>) entities.get(ename)).get("op");
      Map<String, Object> ops = new TreeMap<>(opsraw instanceof Map
          ? (Map<String, Object>) opsraw : Map.of());

      for (Map.Entry<String, Object> oe : ops.entrySet()) {
        String opname = oe.getKey();
        for (Map<String, Object> point : reachable(ename, ops, opname)) {
          String label = labelOf(ename, opname, point);
          Map<String, Object> rb = point.get("body") instanceof Map
              ? (Map<String, Object>) point.get("body") : Map.of();
          Map<String, Object> rs = point.get("response") instanceof Map
              ? (Map<String, Object>) point.get("response") : Map.of();
          Object rbkind = rb.get("kind");

          if (("form".equals(rbkind) || "multipart".equals(rbkind)) && WRITES.contains(opname)) {
            out.add(new Case(label + " sends a " + rbkind + " body", (client) -> {
              Map<String, Object> data = new LinkedHashMap<>();
              data.putAll(params(point));
              data.putAll(select(point));
              List<Expect> expect = plan(client, rb, data);
              answer(200, "application/json", json());
              SdkEntity ent = (SdkEntity) accessor.invoke(client, new Object[] {null});
              call(ent, opname, new Class<?>[] {Map.class, Map.class}, data, null);
              Arrived got = arrived();
              if ("form".equals(rbkind)) {
                assertEquals(rb.get("media"), got.type());
                assertEquals(expect, only(form(got), expect));
              }
              else {
                assertEquals(expect, only(multipart(got), expect));
              }
            }));
          }

          if ("raw".equals(rbkind) && WRITES.contains(opname)) {
            out.add(new Case(label + " refuses a bare stream past limit.buffer, read no further",
                (client) -> {
                  Map<String, Object> opts = new LinkedHashMap<>();
                  opts.put("base", base);
                  opts.put("auth", new LinkedHashMap<>(Map.of("active", false)));
                  opts.put("limit", new LinkedHashMap<>(Map.of("buffer", 1024)));
                  ProjectNameSDK small = new ProjectNameSDK(RunnerSupport.atPath(opts));
                  int[] pulled = {0};
                  InputStream stream = new InputStream() {
                    public int read() {
                      return -1;
                    }

                    public int read(byte[] buf, int off, int len) {
                      if (64 <= pulled[0]) {
                        return -1;
                      }
                      pulled[0]++;
                      int n = Math.min(512, len);
                      java.util.Arrays.fill(buf, off, off + n, (byte) 0);
                      return n;
                    }
                  };
                  SdkEntity ent = (SdkEntity) accessor.invoke(small, new Object[] {null});
                  ent.data(params(point));
                  ent.match(params(point));
                  Map<String, Object> data = new LinkedHashMap<>(params(point));
                  data.putAll(select(point));
                  data.put("$body", stream);
                  SdkError refused = null;
                  try {
                    call(ent, opname, new Class<?>[] {Map.class, Map.class}, data, null);
                  }
                  catch (SdkError err) {
                    refused = err;
                  }
                  assertNotNull(refused, "a bare stream past limit.buffer was sent");
                  assertEquals("binary_too_large", refused.code);
                  assertTrue(refused.getMessage().contains("client.binary.stream("),
                      refused.getMessage());
                  assertTrue(pulled[0] <= 4, "the stream was read on to chunk " + pulled[0]);
                  synchronized (arrivals) {
                    assertTrue(arrivals.isEmpty(), "the body was sent");
                  }
                  answer(200, "application/json", json());
                  data.put("$body", new java.io.ByteArrayInputStream(new byte[1024]));
                  call(ent, opname, new Class<?>[] {Map.class, Map.class}, data, null);
                  assertEquals(1024, arrived().body().length);
                }));
            boolean bin = Boolean.TRUE.equals(rb.get("binary"));
            boolean slot = writesSlot(ops, opname, point);
            // An upload session's append is its driver's, not a slot.
            if (!isSession(accessor)) {
                out.add(new Case(label + " sends a raw " + (bin ? "binary" : "text") + " body",
                  (client) -> {
                    answer(200, "application/json", json());
                    SdkEntity ent = (SdkEntity) accessor.invoke(client, new Object[] {null});
                    ent.data(params(point));
                    ent.match(params(point));
                    if (slot) {
                      Object h = handle(ent, action(point));
                      Object got = call(h, "put", new Class<?>[] {Object.class},
                          client.binary.bytes(content(label), null, (String) rb.get("media")));
                      assertSame(ent, got);
                      assertArrayEquals(content(label), arrived().body());
                    }
                    else if (bin) {
                      Map<String, Object> data = new LinkedHashMap<>(params(point));
                      data.putAll(select(point));
                      data.put("$body", client.binary.bytes(content(label), null,
                          (String) rb.get("media")));
                      assertSame(ent, call(ent, opname, new Class<?>[] {Map.class, Map.class},
                          data, null));
                      assertArrayEquals(content(label), arrived().body());
                    }
                    else {
                      Map<String, Object> data = new LinkedHashMap<>(params(point));
                      data.putAll(select(point));
                      data.put("$body", "text \"" + label + "\"\n");
                      call(ent, opname, new Class<?>[] {Map.class, Map.class}, data, null);
                      assertEquals("text \"" + label + "\"\n",
                          new String(arrived().body(), StandardCharsets.UTF_8));
                    }
                    assertEquals(rb.get("media"), arrived().type());
                  }));
            }
          }

          if ("raw".equals(rs.get("kind")) && "load".equals(opname)) {
            boolean bin = Boolean.TRUE.equals(rs.get("binary"));
            out.add(new Case(label + " reads a raw " + (bin ? "binary" : "text") + " body",
                (client) -> {
                  SdkEntity ent = (SdkEntity) accessor.invoke(client, new Object[] {null});
                  ent.data(params(point));
                  ent.match(params(point));
                  Map<String, Object> req = new LinkedHashMap<>(params(point));
                  req.putAll(select(point));
                  if (bin) {
                    answer(200, (String) rs.get("media"), content(label));
                    Object h = handle(ent, action(point));
                    byte[] bytes = (byte[]) call(h, "bytes", new Class<?>[] {});
                    assertArrayEquals(content(label), bytes);
                    SdkError refused = null;
                    try {
                      ent.load(req, null);
                    }
                    catch (SdkError err) {
                      refused = err;
                    }
                    assertNotNull(refused, "a plain load of bytes was not refused");
                    assertEquals("binary_sink_required", refused.code);
                  }
                  else {
                    answer(200, (String) rs.get("media"),
                        ("café " + label).getBytes(StandardCharsets.UTF_8));
                    Map<String, Object> explain = new LinkedHashMap<>();
                    Map<String, Object> ctrl = new LinkedHashMap<>();
                    ctrl.put("explain", explain);
                    Object got = ent.load(req, ctrl);
                    assertSame(ent, got);
                    assertEquals("café " + label,
                        ((Map<String, Object>) ent.data()).get("$body"));
                    assertEquals("café " + label,
                        ((Map<String, Object>) explain.get("result")).get("text"));
                  }
                }));
          }
        }
      }
    }
    out.addAll(storeCases(acc));
    return out;
  }

  private static ProjectNameSDK offline(Map<String, Object> entity, Map<String, Object> binary) {
    Map<String, Object> testopts = new LinkedHashMap<>();
    testopts.put("entity", entity);
    if (binary != null) {
      testopts.put("binary", binary);
    }
    return ProjectNameSDK.testSDK(testopts, null);
  }

  private static Map<String, Object> nest(Object... pairs) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < pairs.length; i += 2) {
      out.put((String) pairs[i], pairs[i + 1]);
    }
    return out;
  }

  private static Object store(ProjectNameSDK client) throws Exception {
    for (Object f : client.features) {
      if ("test".equals(((JAVAPACKAGE.core.Feature) f).getName())) {
        return call(f, "slots", new Class<?>[] {});
      }
    }
    return null;
  }

  // The test feature's byte store, offline: a slot never written, a seeded
  // one, a round trip outside the record, and a multipart field's slot.
  private static List<Case> storeCases(Map<String, Method> acc) {
    List<Case> out = new ArrayList<>();
    Map<String, Object> entities = (Map<String, Object>) config().get("entity");
    for (Map.Entry<String, Method> ae : acc.entrySet()) {
      String ename = ae.getKey();
      Method accessor = ae.getValue();
      Map<String, Object> ops = (Map<String, Object>) ((Map<String, Object>) entities.get(ename))
          .getOrDefault("op", Map.of());
      Map<String, Map<String, Object>> reads = new TreeMap<>();
      for (Map<String, Object> point : reachable(ename, ops, "load")) {
        if (rawBinary(point.get("response"))) {
          reads.put(action(point) == null ? "" : action(point), point);
        }
      }

      if (!reads.isEmpty()) {
        out.add(new Case(ename + ": data() refuses a binary source, and keeps the record it had",
            (client) -> {
              SdkEntity ent = (SdkEntity) accessor.invoke(client, new Object[] {null});
              ent.data(nest("title", "kept"));
              SdkError refused = null;
              try {
                ent.data(nest("title", "lost", "meta", nest("file", client.binary.bytes("x"))));
              }
              catch (SdkError err) {
                refused = err;
              }
              assertNotNull(refused, "data() took a source");
              assertEquals("binary_source_refused", refused.code);
              assertTrue(refused.getMessage().contains("meta.file"), refused.getMessage());
              assertEquals(nest("title", "kept"), ent.data());
            }));
      }

      for (Map.Entry<String, Map<String, Object>> re : reads.entrySet()) {
        String slot = re.getKey();
        Map<String, Object> point = re.getValue();
        out.add(new Case(ename + ": slot \"" + slot + "\" never written answers 404, and a "
            + "seeded one its bytes", (client) -> {
              SdkEntity ent = (SdkEntity) accessor.invoke(
                  offline(nest(ename, nest("p1", params(point))), null), new Object[] {null});
              ent.data(params(point));
              ent.match(params(point));
              SdkError missing = null;
              try {
                handle(ent, "".equals(slot) ? null : slot);
                call(handle(ent, "".equals(slot) ? null : slot), "bytes", new Class<?>[] {});
              }
              catch (SdkError err) {
                missing = err;
              }
              assertNotNull(missing, "a slot never written answered");
              assertEquals(404, missing.status);

              Map<String, Object> rs = (Map<String, Object>) point.get("response");
              SdkEntity seeded = (SdkEntity) accessor.invoke(offline(
                  nest(ename, nest("p1", params(point))),
                  nest(ename, nest("p1", nest("".equals(slot) ? "$body" : slot,
                      nest("data", "seed\u0000" + slot, "type", rs.get("media")))))),
                  new Object[] {null});
              seeded.data(params(point));
              seeded.match(params(point));
              assertArrayEquals(("seed\u0000" + slot).getBytes(StandardCharsets.UTF_8),
                  (byte[]) call(handle(seeded, "".equals(slot) ? null : slot), "bytes",
                      new Class<?>[] {}));
            }));
      }

      for (String opname : WRITES) {
        for (Map<String, Object> point : reachable(ename, ops, opname)) {
          Map<String, Object> rb = point.get("body") instanceof Map
              ? (Map<String, Object>) point.get("body") : Map.of();
          String slot = action(point) == null ? "" : action(point);
          if ("raw".equals(rb.get("kind")) && Boolean.TRUE.equals(rb.get("binary"))
              && reads.containsKey(slot)) {
            out.add(new Case(ename + "." + opname + ": slot \"" + slot
                + "\" round-trips offline, outside the record", (client) -> {
                  ProjectNameSDK sdk = offline(nest(ename, nest("p1", params(point))), null);
                  SdkEntity ent = (SdkEntity) accessor.invoke(sdk, new Object[] {null});
                  ent.data(params(point));
                  Map<String, Object> match = params(reads.get(slot));
                  match.putAll(params(point));
                  ent.match(match);
                  byte[] bytes = content("offline " + slot);
                  Object h = handle(ent, "".equals(slot) ? null : slot);
                  assertSame(ent, call(h, "put", new Class<?>[] {Object.class},
                      sdk.binary.bytes(bytes, null, (String) rb.get("media"))));
                  assertArrayEquals(bytes, (byte[]) call(h, "bytes", new Class<?>[] {}));
                  assertFalse(String.valueOf(ent.data()).contains("offline"),
                      "the bytes reached the record");
                  Map<String, Object> desc = (Map<String, Object>) ((Map<String, Object>)
                      ((Map<String, Object>) store(sdk)).get(ename)).get("p1");
                  Map<String, Object> one = (Map<String, Object>) desc.get(slot);
                  assertEquals(List.of("etag", "size", "type"), new ArrayList<>(new TreeMap<>(one)
                      .keySet()));
                  assertEquals(bytes.length, ((Number) one.get("size")).intValue());
                }));
          }
          // A raw binary body that is no slot is the operation's own: in test
          // mode it answers as declared, a record or text, and no bytes are kept.
          if (rawBinary(rb) && !slots(ops).containsKey(slot) && !isSession(accessor)) {
            out.add(new Case(ename + "." + opname
                + ": a plain raw binary body answers a record offline", (client) -> {
                  ProjectNameSDK sdk = offline(nest(ename, nest("p1", params(point))), null);
                  SdkEntity ent = (SdkEntity) accessor.invoke(sdk, new Object[] {null});
                  if (!"create".equals(opname)) {
                    ent.data(params(point));
                    ent.match(params(point));
                  }
                  Map<String, Object> data = new LinkedHashMap<>(params(point));
                  data.putAll(select(point));
                  data.put("$body", sdk.binary.bytes(content("plain " + opname), null,
                      (String) rb.get("media")));
                  assertSame(ent, call(ent, opname, new Class<?>[] {Map.class, Map.class}, data,
                      null));
                  Map<String, Object> record = (Map<String, Object>) ent.data();
                  assertNotNull(record, "no record was answered");
                  Map<String, Object> rs = (Map<String, Object>) point.get("response");
                  if (rs == null || !"raw".equals(rs.get("kind"))) {
                    assertNotNull(record.get("id"), "the record has no id: " + record);
                  }
                  assertFalse(String.valueOf(record).contains("plain "), "the bytes reached the record");
                  Object kept = ((Map<String, Object>) store(sdk)).get(ename);
                  assertTrue(kept == null || ((Map<String, Object>) kept).isEmpty(),
                      "bytes were kept: " + kept);
                }));
          }
          if ("multipart".equals(rb.get("kind")) && "create".equals(opname)) {
            Object fields = rb.get("fields");
            for (Object f : fields instanceof List ? (List<Object>) fields : List.of()) {
              Map<String, Object> field = (Map<String, Object>) f;
              String name = String.valueOf(field.get("name"));
              if (!Boolean.TRUE.equals(field.get("binary")) || !reads.containsKey(name)) {
                continue;
              }
              out.add(new Case(ename + ".create: multipart field \"" + name
                  + "\" fills its slot offline", (client) -> {
                    ProjectNameSDK sdk = offline(nest(ename, new LinkedHashMap<>()), null);
                    byte[] bytes = content("part " + name);
                    SdkEntity ent = (SdkEntity) accessor.invoke(sdk, new Object[] {null});
                    Map<String, Object> data = new LinkedHashMap<>(params(point));
                    data.putAll(select(point));
                    data.put(name, sdk.binary.bytes(bytes, null, (String) field.get("media")));
                    ent.create(data, null);
                    assertFalse(String.valueOf(ent.data()).contains("part "),
                        "the bytes reached the record");
                    Map<String, Object> made = (Map<String, Object>) ent.data();
                    Map<String, Object> match = new LinkedHashMap<>();
                    for (String key : params(reads.get(name)).keySet()) {
                      match.put(key, made.containsKey(key) ? made.get(key) : made.get("id"));
                    }
                    ent.match(match);
                    assertArrayEquals(bytes, (byte[]) call(handle(ent, name), "bytes",
                        new Class<?>[] {}));
                  }));
            }
          }
        }
      }
    }
    return out;
  }

  @BeforeAll
  public static void listen() throws Exception {
    server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.createContext("/", (exchange) -> {
      byte[] body = exchange.getRequestBody().readAllBytes();
      String type = exchange.getRequestHeaders().getFirst("content-type");
      synchronized (arrivals) {
        arrivals.add(new Arrived(exchange.getRequestMethod(),
            exchange.getRequestURI().toString(), type == null ? "" : type, body));
      }
      Answer a = answer;
      exchange.getResponseHeaders().set("content-type", a.type());
      exchange.sendResponseHeaders(a.status(), 0 == a.body().length ? -1 : a.body().length);
      try (OutputStream os = exchange.getResponseBody()) {
        os.write(a.body());
      }
    });
    server.start();
    base = "http://127.0.0.1:" + server.getAddress().getPort();
  }

  @AfterAll
  public static void report() {
    LEFT.keySet().forEach(System.out::println);
    System.out.println("codec: ran " + ran + " case(s), " + failed + " failed");
    if (originsRan) {
      List<String> lack = new ArrayList<>();
      if (!originRead) {
        lack.add("no read slot to follow");
      }
      if (!originWrite) {
        lack.add("no write slot to refuse");
      }
      if (!lack.isEmpty()) {
        System.out.println("binary: origins has " + String.join(" and ", lack));
      }
      System.out.println("binary: origins refused " + refusedHops + " redirect(s), followed "
          + followedHops + ", leaked " + leaked + " credential(s)");
    }
    else {
      System.out.println("binary: origins skipped, this SDK declares no binary slot");
      System.out.println("binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)");
    }
    for (HttpServer one : new HttpServer[] {server, api, other}) {
      if (one != null) {
        one.stop(0);
      }
    }
  }

  // A slot's transfer and other origins, through the client's own handle: the
  // API redirects, a second origin records what reaches it. A download follows
  // bare of every credential, an upload is refused, and the Location's query
  // never reaches a diagnostic.

  private static final String SECRET = "ORIGIN-SECRET-w2e3r4t5";

  private static final String CAPABILITY = "CAPSIG-q1w2e3r4t5";

  private record Hop(String where, String method, String url, Map<String, List<String>> headers) {}

  private static final List<Hop> hops = new ArrayList<>();

  private static HttpServer api;

  private static HttpServer other;

  private static boolean originsRan;

  private static boolean originRead;

  private static boolean originWrite;

  private static int refusedHops;

  private static int followedHops;

  private static int leaked;

  private static HttpServer origin(String where) throws Exception {
    HttpServer one = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    one.createContext("/", (exchange) -> {
      exchange.getRequestBody().readAllBytes();
      String method = exchange.getRequestMethod();
      synchronized (hops) {
        hops.add(new Hop(where, method, String.valueOf(exchange.getRequestURI()),
            new TreeMap<>(exchange.getRequestHeaders())));
      }
      if ("other".equals(where)) {
        String want = exchange.getRequestHeaders().getFirst("x-want");
        byte[] body = ("GET".equals(method) ? "FAR-BYTES" : "{}")
            .getBytes(StandardCharsets.UTF_8);
        exchange.getResponseHeaders().set("content-type",
            want == null ? "application/octet-stream" : want);
        exchange.sendResponseHeaders(200, body.length);
        try (OutputStream os = exchange.getResponseBody()) {
          os.write(body);
        }
        return;
      }
      exchange.getResponseHeaders().set("location", "http://localhost:"
          + other.getAddress().getPort() + "/far?sig=" + CAPABILITY);
      exchange.sendResponseHeaders("GET".equals(method) ? 302 : 307, -1);
      exchange.close();
    });
    one.start();
    return one;
  }

  private static List<String> wheres() {
    synchronized (hops) {
      return hops.stream().map(Hop::where).toList();
    }
  }

  // The credential where a listener may see it: where this API's own auth
  // puts it (a header, a Basic pair, a cookie, the query), or in the header
  // these cases set, which is all an API declaring no auth carries.
  private static boolean carries(Hop h) {
    if (String.valueOf(h.headers()).contains(SECRET) || h.url().contains(SECRET)) {
      return true;
    }
    for (Map.Entry<String, List<String>> e : h.headers().entrySet()) {
      if (!"authorization".equalsIgnoreCase(e.getKey())) {
        continue;
      }
      for (String v : e.getValue()) {
        Matcher m = Pattern.compile("(?i)^basic\\s+(\\S+)").matcher(v);
        if (m.find() && new String(Base64.getDecoder().decode(m.group(1)),
            StandardCharsets.UTF_8).contains(SECRET)) {
          return true;
        }
      }
    }
    return false;
  }

  private static void bare() {
    synchronized (hops) {
      assertTrue(hops.stream().anyMatch((h) -> "api".equals(h.where()) && carries(h)),
          "the API itself was not sent the credential");
      for (Hop h : hops) {
        if ("other".equals(h.where()) && carries(h)) {
          leaked++;
        }
      }
    }
    assertEquals(0, leaked, "a credential reached another origin");
  }

  @TestFactory
  public Stream<DynamicTest> origins() throws Exception {
    if (api == null) {
      api = origin("api");
      other = origin("other");
    }
    String apibase = "http://127.0.0.1:" + api.getAddress().getPort();
    Map<String, Object> entities = (Map<String, Object>) config().get("entity");
    List<DynamicTest> out = new ArrayList<>();
    for (Map.Entry<String, Method> ae : accessors().entrySet()) {
      Method accessor = ae.getValue();
      if (isSession(accessor)) {
        continue;
      }
      Map<String, Object> ops = (Map<String, Object>) ((Map<String, Object>) entities
          .get(ae.getKey())).getOrDefault("op", Map.of());
      for (String opname : List.of("load", "update", "patch", "create")) {
        for (Map<String, Object> point : reachable(ae.getKey(), ops, opname)) {
          Map<String, Object> rs = point.get("response") instanceof Map
              ? (Map<String, Object>) point.get("response") : Map.of();
          Map<String, Object> rb = point.get("body") instanceof Map
              ? (Map<String, Object>) point.get("body") : Map.of();
          boolean read = "load".equals(opname) && "raw".equals(rs.get("kind"))
              && Boolean.TRUE.equals(rs.get("binary"));
          boolean write = !"load".equals(opname) && writesSlot(ops, opname, point);
          if (!read && !write) {
            continue;
          }
          originRead |= read;
          originWrite |= write;
          String slot = action(point);
          out.add(DynamicTest.dynamicTest(ae.getKey() + " slot \"" + (slot == null ? "" : slot)
              + "\": " + (read ? "a download follows to another origin, bare"
              : "an upload never follows to another origin"), () -> {
                synchronized (hops) {
                  hops.clear();
                }
                Map<String, Object> headers = new LinkedHashMap<>();
                headers.put("authorization", "Bearer " + SECRET);
                headers.put("x-want", read ? rs.get("media") : "application/json");
                Map<String, Object> opts = new LinkedHashMap<>(RunnerSupport.credential(SECRET, SECRET));
                opts.put("base", apibase);
                opts.put("clean", Map.of("values", List.of(SECRET)));
                opts.put("headers", headers);
                ProjectNameSDK client =
                    new ProjectNameSDK(RunnerSupport.atPath(RunnerSupport.signed(opts)));
                Utility utility = client.getRootCtx().utility;
                Utility.FetcherFn sent = utility.fetcher;
                Context[] call = new Context[1];
                utility.fetcher = (ctx, url, fetchdef) -> {
                  call[0] = ctx;
                  return sent.fetch(ctx, url, fetchdef);
                };
                SdkEntity ent = (SdkEntity) accessor.invoke(client, new Object[] {null});
                ent.data(params(point));
                ent.match(params(point));
                Object h = handle(ent, slot);
                Map<String, Object> explain = new LinkedHashMap<>();
                Map<String, Object> ctrl = new LinkedHashMap<>();
                ctrl.put("explain", explain);
                if (read) {
                  byte[] got = (byte[]) call(h, "bytes", new Class<?>[] {Map.class, Map.class},
                      null, ctrl);
                  assertEquals("FAR-BYTES", new String(got, StandardCharsets.UTF_8));
                  assertEquals(List.of("api", "other"), wheres());
                  Object masked = client.getUtility().clean.apply(call[0], "at " + CAPABILITY);
                  assertFalse(String.valueOf(masked).contains(CAPABILITY),
                      "the call did not mask the link");
                  bare();
                  followedHops++;
                }
                else {
                  SdkError refused = null;
                  try {
                    call(h, "put", new Class<?>[] {Object.class, Map.class, Map.class},
                        client.binary.bytes("UP", null, (String) rb.get("media")), null, ctrl);
                  }
                  catch (SdkError err) {
                    refused = err;
                  }
                  assertNotNull(refused, "the upload followed the redirect");
                  assertEquals("binary_redirect_refused", refused.code);
                  assertEquals(List.of("api"), wheres());
                  assertNotNull(explain.get("fetchdef"), "the explain record has no fetchdef");
                  assertNotNull(explain.get("err"), "the explain record has no err");
                  assertFalse((refused.getMessage() + refused + explain).contains(CAPABILITY),
                      "the Location reached a diagnostic");
                  refusedHops++;
                }
              }));
        }
      }
    }
    // An SDK that declares no binary slot has no transfer to redirect.
    org.junit.jupiter.api.Assumptions.assumeFalse(out.isEmpty(), "this SDK declares no binary slot");
    originsRan = true;
    return out.stream();
  }

  // A limit.buffer that is not a whole number of bytes is no limit: a raw body
  // is read within the default.
  @Test
  public void aFractionalBufferLimitReadsARawBodyWithinTheDefault() {
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(
        nest("base", "http://127.0.0.1:1", "auth", nest("active", false))));
    Utility utility = client.getRootCtx().utility;
    Assumptions.assumeTrue(utility.codec.get("raw") != null,
        "this SDK was generated without a raw codec");
    Context ctx = OmniResolver.omniCtx(nest(
        "options", RunnerSupport.atPath(nest("limit", nest("buffer", 2.5))),
        "point", nest("response", nest("kind", "raw", "media", "text/plain")),
        "response", nest("status", 200, "body", "01234567",
            "headers", nest("content-length", "8", "content-type", "text/plain")),
        "result", nest("status", 200, "headers", nest())), client, utility);
    utility.resultBody.apply(ctx);
    assertEquals(nest("$body", "01234567"), ctx.result.body, String.valueOf(ctx.result.err));
  }

  @Test
  public void thisSdkHasAPointToDrive() {
    List<Case> cases = cases();
    Map<String, Boolean> coded = coded();
    assertFalse(coded.isEmpty(), "no form, multipart or raw point was found");
    List<String> missed = new ArrayList<>();
    coded.forEach((label, driven) -> {
      if (driven && !LEFT.containsValue(label)
          && cases.stream().noneMatch((kase) -> kase.name().startsWith(label + " "))) {
        missed.add(label);
      }
    });
    assertEquals(List.of(), missed, "no case drives these");
    Assumptions.assumeTrue(coded.containsValue(true), "the suite sends what a write sends and reads"
        + " what a load reads, so it drives none of " + String.join(", ", coded.keySet()));
  }

  // The handle over a recording entity, with the slots of every kind.
  private static Object stubHandle(List<Object[]> calls, String slot) throws Exception {
    Class<?> handle;
    Class<?> def;
    try {
      handle = Class.forName(HANDLE + "$BinaryHandle");
      def = Class.forName(HANDLE + "$SlotDef");
    }
    catch (ClassNotFoundException e) {
      Assumptions.abort("this SDK was generated without a binary handle");
      return null;
    }
    java.lang.reflect.Constructor<?> mk = def.getConstructor(String.class, String.class,
        String.class);
    Map<String, Object> slots = new LinkedHashMap<>();
    slots.put("", mk.newInstance("", "load", null));
    slots.put("audio", mk.newInstance("audio", "load", "update"));
    slots.put("cover", mk.newInstance("cover", null, "create"));
    SdkEntity[] self = new SdkEntity[1];
    self[0] = (SdkEntity) Proxy.newProxyInstance(SdkEntity.class.getClassLoader(),
        new Class<?>[] {SdkEntity.class}, (proxy, method, args) -> {
          if ("getName".equals(method.getName())) {
            return "episode";
          }
          calls.add(new Object[] {method.getName(), args[0], args[1]});
          Map<String, Object> transfer =
              (Map<String, Object>) ((Map<String, Object>) args[1]).get("transfer");
          if ("read".equals(transfer.get("direction"))) {
            transfer.put("bytes", content("handle"));
          }
          return self[0];
        });
    return handle.getConstructors()[0].newInstance(self[0], null, slots, slot);
  }

  private static String code(Exception err) {
    return err instanceof SdkError ? ((SdkError) err).code : String.valueOf(err);
  }

  @Test
  public void aHandleReadIsOneLoadOfTheSlotsAction() throws Exception {
    List<Object[]> calls = new ArrayList<>();
    Map<String, Object> explain = new LinkedHashMap<>();
    Map<String, Object> ctrl = new LinkedHashMap<>();
    ctrl.put("explain", explain);
    Object got = call(stubHandle(calls, "audio"), "bytes",
        new Class<?>[] {Map.class, Map.class}, null, ctrl);
    assertArrayEquals(content("handle"), (byte[]) got);
    assertEquals(1, calls.size());
    assertEquals("load", calls.get(0)[0]);
    assertEquals(Map.of("$action", "audio"), calls.get(0)[1]);
    Map<String, Object> sent = (Map<String, Object>) calls.get(0)[2];
    assertSame(explain, sent.get("explain"));
    assertEquals("audio", ((Map<String, Object>) sent.get("transfer")).get("slot"));
    assertEquals("read", ((Map<String, Object>) sent.get("transfer")).get("direction"));

    calls.clear();
    call(stubHandle(calls, ""), "bytes", new Class<?>[] {});
    assertEquals("load", calls.get(0)[0]);
    assertEquals(Map.of(), calls.get(0)[1]);
  }

  @Test
  public void aHandleWriteSendsTheSourceAndResolvesToTheEntity() throws Exception {
    List<Object[]> calls = new ArrayList<>();
    Object src = PROBE.binary.bytes(content("put"), null, "audio/wav");
    Object got = call(stubHandle(calls, "audio"), "put", new Class<?>[] {Object.class}, src);
    assertEquals("update", calls.get(0)[0]);
    assertEquals(Map.of("$action", "audio", "$body", src), calls.get(0)[1]);
    assertEquals("write", ((Map<String, Object>) ((Map<String, Object>) calls.get(0)[2])
        .get("transfer")).get("direction"));
    assertTrue(got instanceof SdkEntity);

    calls.clear();
    call(stubHandle(calls, "cover"), "put", new Class<?>[] {Object.class}, src);
    assertEquals("create", calls.get(0)[0]);
    assertEquals(1, calls.size());
  }

  @Test
  public void aHandleRefusesWhatCoreCannotDo() throws Exception {
    List<Object[]> calls = new ArrayList<>();
    Object h = stubHandle(calls, "audio");
    for (String what : List.of("save", "stream", "open")) {
      Exception err = null;
      try {
        if ("save".equals(what)) {
          call(h, what, new Class<?>[] {Object.class}, "x");
        }
        else {
          call(h, what, new Class<?>[] {});
        }
      }
      catch (Exception e) {
        err = e;
      }
      assertEquals("binary_feature_inactive", code(err), what);
    }
    Exception ranged = null;
    try {
      call(h, "bytes", new Class<?>[] {Map.class, Map.class}, Map.of("range", "0-1"), null);
    }
    catch (Exception e) {
      ranged = e;
    }
    assertEquals("binary_feature_inactive", code(ranged));

    Object[][] refused = {
        {"nope", "bytes", "binary_slot_unknown"},
        {"cover", "bytes", "binary_slot_direction"},
        {"", "put", "binary_slot_direction"},
    };
    for (Object[] r : refused) {
      Exception err = null;
      try {
        Object hh = stubHandle(calls, (String) r[0]);
        if ("bytes".equals(r[1])) {
          call(hh, "bytes", new Class<?>[] {});
        }
        else {
          call(hh, "put", new Class<?>[] {Object.class}, "x");
        }
      }
      catch (Exception e) {
        err = e;
      }
      assertEquals(r[2], code(err), r[0] + " " + r[1]);
    }
    assertTrue(calls.isEmpty(), "a refused call ran an operation");
  }

  @TestFactory
  public Stream<DynamicTest> codec() {
    return cases().stream().map((kase) -> DynamicTest.dynamicTest(kase.name(), () -> {
      ran++;
      synchronized (arrivals) {
        arrivals.clear();
      }
      answer(200, "application/json", new byte[0]);
      try {
        kase.run().run(new ProjectNameSDK(RunnerSupport.atPath(offline(base))));
      }
      catch (Throwable err) {
        failed++;
        throw err;
      }
    }));
  }

  // The core read, without the binary feature, holds a file to the feature's
  // rules: the bytes as stored, a declared type, the whole declared length.
  private static Object coreHandle(List<Map<String, Object>> sent, int status,
      Map<String, Object> headers, Object body) throws Exception {
    Map<String, Object> read = null;
    String accessor = null;
    Map<String, Object> entities = (Map<String, Object>) config().get("entity");
    for (Map.Entry<String, Method> ae : accessors().entrySet()) {
      if (isSession(ae.getValue())) {
        continue;
      }
      Map<String, Object> ops = (Map<String, Object>) ((Map<String, Object>) entities
          .get(ae.getKey())).getOrDefault("op", Map.of());
      for (Map<String, Object> point : reachable(ae.getKey(), ops, "load")) {
        if (read == null && rawBinary(point.get("response"))) {
          read = point;
          accessor = ae.getKey();
        }
      }
    }
    Assumptions.assumeTrue(read != null, "this SDK has no binary read");
    java.util.function.BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
      sent.add((Map<String, Object>) def.get("headers"));
      Map<String, Object> res = new LinkedHashMap<>();
      res.put("status", status);
      res.put("statusText", "OK");
      res.put("headers", headers);
      res.put("body", body);
      return res;
    };
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("base", "http://api.test");
    opts.put("auth", new LinkedHashMap<>(Map.of("active", false)));
    opts.put("system", new LinkedHashMap<>(Map.of("fetch", fetch)));
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(opts));
    SdkEntity ent = (SdkEntity) accessors().get(accessor).invoke(client, new Object[] {null});
    ent.data(params(read));
    ent.match(params(read));
    return handle(ent, action(read));
  }

  private static Map<String, Object> mediaHeaders(Object... pairs) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < pairs.length; i += 2) {
      out.put((String) pairs[i], pairs[i + 1]);
    }
    return out;
  }

  private static SdkError coreRefusal(Object handle) throws Exception {
    try {
      call(handle, "bytes", new Class<?>[] {});
    }
    catch (SdkError err) {
      return err;
    }
    throw new AssertionError("expected a refusal");
  }

  @Test
  public void coreReadRefusesACodedAnswerAnotherTypeAndAShortBody() throws Exception {
    byte[] file = ("CORE-" + "c".repeat(95)).getBytes(StandardCharsets.UTF_8);
    String media = null;
    List<Map<String, Object>> probe = new ArrayList<>();
    Object first = coreHandle(probe, 200, Map.of(), file);
    Map<String, Object> entities = (Map<String, Object>) config().get("entity");
    for (Map.Entry<String, Object> e : entities.entrySet()) {
      Map<String, Object> ops = (Map<String, Object>) ((Map<String, Object>) e.getValue())
          .getOrDefault("op", Map.of());
      for (Map<String, Object> point : reachable(e.getKey(), ops, "load")) {
        if (media == null && rawBinary(point.get("response"))) {
          media = String.valueOf(((Map<String, Object>) point.get("response")).get("media"));
        }
      }
    }
    assertNotNull(first);
    String type = media;
    String length = String.valueOf(file.length);

    List<Map<String, Object>> sent = new ArrayList<>();
    Object whole = coreHandle(sent, 200, mediaHeaders("content-type", type, "content-length",
        length, "content-encoding", "identity, IDENTITY"), new java.io.ByteArrayInputStream(file));
    assertArrayEquals(file, (byte[]) call(whole, "bytes", new Class<?>[] {}));
    List<Object> asked = new ArrayList<>();
    sent.get(0).forEach((k, v) -> {
      if ("accept-encoding".equalsIgnoreCase(k)) {
        asked.add(v);
      }
    });
    assertEquals(List.of("identity"), asked);

    SdkError coded = coreRefusal(coreHandle(new ArrayList<>(), 200, mediaHeaders("content-type",
        type, "content-length", length, "content-encoding", "gzip"),
        new java.io.ByteArrayInputStream(file)));
    assertEquals("binary_type_unexpected", coded.code, coded.getMessage());
    assertTrue(coded.getMessage().contains("content-encoding gzip"), coded.getMessage());

    SdkError other = coreRefusal(coreHandle(new ArrayList<>(), 200,
        mediaHeaders("content-type", "text/html"), new java.io.ByteArrayInputStream(
            "<b>x".getBytes(StandardCharsets.UTF_8))));
    assertEquals("binary_type_unexpected", other.code, other.getMessage());

    SdkError shortOf = coreRefusal(coreHandle(new ArrayList<>(), 200, mediaHeaders("content-type",
        type, "content-length", "200"), new java.io.ByteArrayInputStream(file)));
    assertEquals("binary_truncated", shortOf.code, shortOf.getMessage());
    assertTrue(shortOf.getMessage().contains("100 of the 200 bytes"), shortOf.getMessage());

    InputStream broken = new InputStream() {
      private int sent = 0;

      @Override
      public int read() throws java.io.IOException {
        if (40 <= this.sent) {
          throw new java.io.IOException("socket hang up");
        }
        this.sent++;
        return 'c';
      }
    };
    SdkError failed = coreRefusal(coreHandle(new ArrayList<>(), 200,
        mediaHeaders("content-type", type), broken));
    assertEquals("binary_truncated", failed.code, failed.getMessage());
    assertFalse(failed.getMessage().contains("socket hang up"), failed.getMessage());
  }
}
