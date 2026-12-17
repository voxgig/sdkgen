package JAVAPACKAGE.sdktest;

// makeOptions over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import static JAVAPACKAGE.sdktest.FeatureHarness.fhMap;

import java.lang.reflect.Modifier;
import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Function;
import java.util.function.Supplier;
import java.util.regex.Pattern;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.OptionEntry;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.BaseFeature;
import JAVAPACKAGE.utility.Option;

public class ConstructionTest {

  static Map<String, Object> config() {
    return fhMap(
        "main", fhMap("name", "Probe"),
        "feature", fhMap("secrets", fhMap(), "test", fhMap()),
        "options", RunnerSupport.atPath(fhMap(
            "base", "https://{region}.api.example.test",
            "server", fhMap("region", "eu"))),
        "servers", List.of(
            fhMap("name", "production", "url", "https://{region}.api.example.test",
                "variables", fhMap("region", "eu")),
            fhMap("name", "sandbox", "url", "https://sandbox.example.test")),
        "credential", List.of(RunnerSupport.pathOf("apikey"), RunnerSupport.pathOf("secret")));
  }

  static Map<String, Object> construct(Map<String, Object> options) {
    ProjectNameSDK client = ProjectNameSDK.testSDK(null, null);
    Utility utility = client.getUtility();
    Context ctx = utility.makeContext.apply(
        fhMap("options", RunnerSupport.atPath(options), "config", config()), null);
    ctx.client = client;
    ctx.utility = utility;
    return utility.makeOptions.apply(ctx);
  }

  static Object base(Map<String, Object> options) {
    return RunnerSupport.atHome(construct(options)).get("base");
  }

  // How a refusal spells passing null at an option's path.
  static String nullAt(String path) {
    String[] keys = path.split("\\.", -1);
    String inner = "null";
    for (int i = keys.length - 1; 0 < i; i--) {
      inner = ("null".equals(inner) ? "Collections.singletonMap(\"" : "Map.of(\"")
          + keys[i] + "\", " + inner + ")";
    }
    return "options.put(\"" + keys[0] + "\", " + inner + ")";
  }

  static void refused(Map<String, Object> options, String code, String... words) {
    SdkError err = assertThrows(SdkError.class, () -> construct(options));
    assertEquals(code, err.code, err.getMessage());
    for (String word : words) {
      assertTrue(err.getMessage().contains(word), word + ": " + err.getMessage());
    }
  }

  @Test
  public void refusesAClientWithNoCredential() {
    String apikey = RunnerSupport.pathOf("apikey");
    String secret = RunnerSupport.pathOf("secret");
    refused(fhMap(), "auth_required", apikey + " and " + secret + " options",
        nullAt(RunnerSupport.pathOf("auth")));
    refused(fhMap("apikey", "k1"), "auth_required", "the " + secret + " option");
    refused(fhMap("apikey", "k1", "secret", ""), "auth_required", "the " + secret + " option");
    refused(fhMap("feature", fhMap("secrets", fhMap("active", false))), "auth_required");
  }

  @Test
  public void exemptions() {
    for (Map<String, Object> options : List.of(
        fhMap("apikey", "k1", "secret", "s1"),
        fhMap("auth", null),
        fhMap("test", fhMap("active", true)),
        fhMap("feature", fhMap("test", fhMap("active", true))),
        fhMap("feature", fhMap("secrets", fhMap("active", true))))) {
      construct(options);
    }
  }

  @Test
  public void namesAServer() {
    assertEquals("https://sandbox.example.test", base(fhMap("auth", null, "server", "sandbox")));
    assertEquals("https://eu.api.example.test", base(fhMap("auth", null, "server", "production")));
    assertEquals("http://localhost:9000",
        base(fhMap("auth", null, "server", "sandbox", "base", "http://localhost:9000")));
    assertEquals("https://eu.api.example.test", base(fhMap("auth", null)));
    assertEquals("https://us.api.example.test",
        base(fhMap("auth", null, "server", fhMap("region", "us"))));
    refused(fhMap("auth", null, "server", "prod"), "server_unknown", "'prod'", "production, sandbox");
    refused(fhMap("auth", null, "server", "prod", "test", fhMap("active", true)), "server_unknown");
  }

  @Test
  public void refusesAFeatureTheSdkDoesNotGenerate() {
    refused(fhMap("auth", null, "feature", fhMap("nosuch", fhMap("active", true))), "feature_unknown",
        "no feature is named 'nosuch'", "the SDK generates secrets, test");
    refused(fhMap("auth", null, "feature", List.of(fhMap("name", "nosuch", "active", true))),
        "feature_unknown", "'nosuch'");
    refused(fhMap("feature", fhMap("nosuch", fhMap("active", true), "secrets", fhMap("active", true))),
        "feature_unknown", "'nosuch'");
    refused(fhMap("auth", null, "clean", fhMap("values", "nosuch"),
        "feature", fhMap("nosuch", fhMap("active", true))),
        "feature_unknown", "no feature is named '[redacted]'");
    construct(fhMap("auth", null, "feature", fhMap("nosuch", fhMap("active", false))));
    construct(fhMap("auth", null, "feature", fhMap("nosuch", fhMap())));
    OptionEntry extend = Option.OPTION.get("extend");
    if (null == extend || null == extend.retired()) {
      construct(fhMap("auth", null, "feature", fhMap("nosuch", fhMap("active", true)),
          "extend", List.of(new BaseFeature("nosuch", "0.0.1", false))));
    }
  }

  // The struct port's message, cleaned: the credential it quotes is masked.
  @Test
  public void refusesAnInvalidOption() {
    String secret = "INVALID-k1j2h3";
    SdkError err = assertThrows(SdkError.class,
        () -> construct(fhMap("apikey", secret, "headers", secret)));
    assertEquals("options_invalid", err.code, err.getMessage());
    assertTrue(err.getMessage().contains(RunnerSupport.pathOf("headers")), err.getMessage());
    assertFalse(err.getMessage().contains(secret), err.getMessage());
  }

  @Test
  public void refusesAServerVariableItCannotFill() {
    String base = "https://api.example.test/bot{zzvar}";
    for (Map<String, Object> server : List.of(fhMap(), fhMap("zzvar", ""))) {
      SdkError err = assertThrows(SdkError.class, () -> new ProjectNameSDK(
          RunnerSupport.atPath(fhMap("base", base, "auth", null, "server", server))));
      assertEquals("server_var_required", err.code, err.getMessage());
      assertTrue(err.getMessage().contains("the server variable 'zzvar' is required"),
          err.getMessage());
      assertTrue(err.getMessage().contains(base), err.getMessage());
    }
  }

  // No caller, a subclass included, can assign the client's options.
  @Test
  public void theClientsOptionsArePrivate() throws Exception {
    int mods = SdkClient.class.getDeclaredField("options").getModifiers();
    assertTrue(Modifier.isPrivate(mods) && Modifier.isFinal(mods), Modifier.toString(mods));
  }

  // A base of its own, so the client takes the first scheme, not a server's.
  static final String KEYLESS_BASE = "https://keyless.example.test";

  // The config's options where the generator sets them.
  static Map<String, Object> configured(Map<String, Object> config) {
    Map<String, Object> options = RunnerSupport.atHome(Helpers.toMapAny(config.get("options")));
    return options == null ? new LinkedHashMap<>() : options;
  }

  // A client built with no credential, outside test mode, as this SDK's config
  // describes it: created, with its one request carrying none, unless the
  // project requires the credential, when construction is refused.
  @Test
  @SuppressWarnings("unchecked")
  public void keyless() {
    Map<String, Object> config = Config.makeConfig();
    Map<String, Object> options = configured(config);
    Map<String, Object> scheme = null;
    if (config.get("schemes") instanceof List && !((List<Object>) config.get("schemes")).isEmpty()) {
      scheme = Helpers.toMapAny(((List<Object>) config.get("schemes")).get(0));
    }
    Object list = scheme != null && scheme.get("credential") instanceof List
        ? scheme.get("credential") : config.get("credential");
    List<String> credential = new ArrayList<>();
    if (list instanceof List) {
      for (Object one : (List<Object>) list) {
        credential.add(String.valueOf(one));
      }
    }
    Map<String, Object> auth = scheme != null && Helpers.toMapAny(scheme.get("auth")) != null
        ? Helpers.toMapAny(scheme.get("auth")) : Helpers.toMapAny(options.get("auth"));
    if (auth == null) {
      auth = new LinkedHashMap<>();
    }
    Assumptions.assumeFalse(scheme != null && "hmac".equals(scheme.get("kind")),
        "keyless: skipped, the first scheme signs, which the hmac feature does");
    for (String name : List.of("apikey", "secret")) {
      Object value = options.get(name);
      Assumptions.assumeFalse(value instanceof String && !"".equals(value),
          "keyless: skipped, this SDK's config sets a credential");
    }

    List<String> urls = new ArrayList<>();
    List<Map<String, String>> sent = new ArrayList<>();
    Utility.FetcherFn fetcher = (ctx, fullurl, fetchdef) -> {
      Map<String, String> headers = new LinkedHashMap<>();
      if (fetchdef.get("headers") instanceof Map) {
        for (Map.Entry<String, Object> header : ((Map<String, Object>) fetchdef.get("headers")).entrySet()) {
          headers.put(header.getKey().toLowerCase(Locale.ROOT), String.valueOf(header.getValue()));
        }
      }
      urls.add(fullurl);
      sent.add(headers);
      Map<String, Object> res = new LinkedHashMap<>();
      res.put("status", 200);
      res.put("ok", true);
      res.put("json", (Supplier<Object>) LinkedHashMap::new);
      return res;
    };
    Map<String, Object> opts = fhMap("base", KEYLESS_BASE, "utility", fhMap("fetcher", fetcher));

    if (!credential.isEmpty()) {
      SdkError err = assertThrows(SdkError.class, () -> new ProjectNameSDK(RunnerSupport.atPath(opts)));
      assertEquals("auth_required", err.code, err.getMessage());
      for (String name : credential) {
        assertTrue(err.getMessage().contains(name), name + ": " + err.getMessage());
      }
      assertTrue(err.getMessage().contains(nullAt(RunnerSupport.pathOf("auth"))), err.getMessage());
      assertEquals(0, sent.size(), "a refused client sent a request");
      System.out.println("keyless: refused without " + String.join(", ", credential));
      return;
    }

    Map<String, Object> res = new ProjectNameSDK(RunnerSupport.atPath(opts))
        .direct(fhMap("path", "/keyless", "method", "GET"));
    assertTrue(Boolean.TRUE.equals(res.get("ok")), "the request failed: " + res.get("err"));
    assertEquals(1, sent.size(), "one request");

    Map<String, String> headers = sent.get(0);
    String seen = urls.get(0) + " " + headers;
    String name = auth.get("name") instanceof String ? (String) auth.get("name") : "";
    String where = auth.get("in") instanceof String ? (String) auth.get("in") : "";
    List<String> absent = new ArrayList<>(List.of("authorization", "cookie"));
    if (("".equals(where) || "header".equals(where)) && !"".equals(name)) {
      absent.add(name.toLowerCase(Locale.ROOT));
    }
    for (String header : absent) {
      assertFalse(headers.containsKey(header), header + " was sent: " + seen);
    }
    Pattern prefixed = Pattern.compile("^(basic|bearer)\\b", Pattern.CASE_INSENSITIVE);
    for (String value : headers.values()) {
      assertFalse(prefixed.matcher(value).find(), "a credential header was sent: " + seen);
    }
    if ("query".equals(where) && !"".equals(name)) {
      String query = URI.create(urls.get(0)).getRawQuery();
      for (String pair : null == query ? new String[0] : query.split("&")) {
        String key = URLDecoder.decode(pair.split("=", 2)[0], StandardCharsets.UTF_8);
        assertFalse(name.equals(key), "the credential parameter was sent: " + seen);
      }
    }
    System.out.println("keyless: sent 1 request, no credential");
  }

  // The names a scheme, else the config, lists under the key.
  @SuppressWarnings("unchecked")
  static List<String> keylessNames(Map<String, Object> scheme, Map<String, Object> config, String key) {
    Object list = scheme != null && scheme.get(key) instanceof List ? scheme.get(key) : config.get(key);
    List<String> names = new ArrayList<>();
    if (list instanceof List) {
      for (Object one : (List<Object>) list) {
        names.add(String.valueOf(one));
      }
    }
    return names;
  }

  // The client reads its options once, from a map of its own that optionsMap
  // copies: a write into its options, at any depth, or a new map assigned
  // there, changes no request.
  @Test
  @SuppressWarnings("unchecked")
  public void aWriteIntoTheOptionsChangesNoRequest() {
    List<String> sent = new ArrayList<>();
    Utility.FetcherFn fetcher = (ctx, fullurl, fetchdef) -> {
      List<String> probes = new ArrayList<>();
      if (fetchdef.get("headers") instanceof Map) {
        for (String name : ((Map<String, Object>) fetchdef.get("headers")).keySet()) {
          String lower = name.toLowerCase(Locale.ROOT);
          if (lower.startsWith("x-probe-")) {
            probes.add(lower);
          }
        }
      }
      probes.sort(null);
      sent.add(fullurl.startsWith(KEYLESS_BASE) + " " + probes);
      Map<String, Object> res = new LinkedHashMap<>();
      res.put("status", 200);
      res.put("ok", true);
      res.put("json", (Supplier<Object>) LinkedHashMap::new);
      return res;
    };
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(fhMap("base", KEYLESS_BASE,
        "auth", null, "headers", fhMap("x-probe-a", "1"), "utility", fhMap("fetcher", fetcher))));
    Runnable call = () -> {
      Map<String, Object> res = client.direct(fhMap("path", "/probe", "method", "GET"));
      assertTrue(Boolean.TRUE.equals(res.get("ok")), "the request failed: " + res.get("err"));
    };
    Context root = client.getRootCtx();

    call.run();
    ((Map<String, Object>) Option.walk(root.options, RunnerSupport.pathOf("headers"))).put("x-probe-b", "2");
    call.run();
    String written = "https://written.example.test";
    String[] at = RunnerSupport.pathOf("base").split("\\.");
    Object up = 1 == at.length ? root.options
        : Option.walk(root.options, String.join(".", java.util.Arrays.copyOf(at, at.length - 1)));
    ((Map<String, Object>) up).put(at[at.length - 1], written);
    call.run();
    root.options = RunnerSupport.atPath(fhMap("base", written, "headers", fhMap("x-probe-c", "3")));
    call.run();
    assertEquals(java.util.Collections.nCopies(4, "true [x-probe-a]"), sent);
    Object held = Option.walk(client.optionsMap(), RunnerSupport.pathOf("headers"));
    List<String> heldProbes = new ArrayList<>();
    for (Object name : ((Map<String, Object>) held).keySet()) {
      if (String.valueOf(name).startsWith("x-probe-")) {
        heldProbes.add(String.valueOf(name));
      }
    }
    assertEquals(List.of("x-probe-a"), heldProbes);
    assertEquals(KEYLESS_BASE, Option.walk(client.optionsMap(), RunnerSupport.pathOf("base")));
  }

  // The keyless client's request answered 401, through the steps an operation
  // takes from its point to its response: the error names the options the
  // scheme takes that the client has not set, and only those. With auth
  // switched off it says that, and with a credential it reads as it always has.
  @Test
  @SuppressWarnings("unchecked")
  public void keyless401() {
    Map<String, Object> config = Config.makeConfig();
    Map<String, Object> options = configured(config);
    Map<String, Object> scheme = null;
    if (config.get("schemes") instanceof List && !((List<Object>) config.get("schemes")).isEmpty()) {
      scheme = Helpers.toMapAny(((List<Object>) config.get("schemes")).get(0));
    }
    List<String> credential = keylessNames(scheme, config, "credential");
    List<String> needs = keylessNames(scheme, config, "needs");
    Assumptions.assumeFalse(scheme != null && "hmac".equals(scheme.get("kind")),
        "keyless: skipped, the first scheme signs, which the hmac feature does");
    for (String name : List.of("apikey", "secret")) {
      Object value = options.get(name);
      Assumptions.assumeFalse(value instanceof String && !"".equals(value),
          "keyless: skipped, this SDK's config sets a credential");
    }

    // What the transport was given last, by lower-cased name.
    Map<String, String> given = new LinkedHashMap<>();
    Utility.FetcherFn fetcher = (ctx, fullurl, fetchdef) -> {
      given.clear();
      if (fetchdef.get("headers") instanceof Map) {
        for (Map.Entry<String, Object> header : ((Map<String, Object>) fetchdef.get("headers")).entrySet()) {
          given.put(header.getKey().toLowerCase(Locale.ROOT), String.valueOf(header.getValue()));
        }
      }
      Map<String, Object> res = new LinkedHashMap<>();
      res.put("status", 401);
      res.put("statusText", "Unauthorized");
      res.put("headers", fhMap("content-type", "application/json"));
      res.put("json", (Supplier<Object>) LinkedHashMap::new);
      return res;
    };
    Map<String, Object> point = fhMap("parts", new ArrayList<>(), "args", fhMap("params", new ArrayList<>()),
        "params", new ArrayList<>(), "alias", fhMap(), "transform", fhMap());

    Function<Map<String, Object>, String> answer = (set) -> {
      Map<String, Object> opts = fhMap("base", KEYLESS_BASE, "utility", fhMap("fetcher", fetcher));
      opts.putAll(set);
      ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(opts));
      Utility utility = client.getUtility();
      Context ctx = utility.makeContext.apply(fhMap("opname", "list", "point", point), client.getRootCtx());
      utility.makeSpec.apply(ctx);
      utility.makeRequest.apply(ctx);
      utility.makeResponse.apply(ctx);
      assertTrue(ctx.result.err instanceof SdkError, String.valueOf(ctx.result.err));
      assertEquals("request_status", ((SdkError) ctx.result.err).code, ctx.result.err.getMessage());
      assertEquals(401, ctx.result.status);
      return ctx.result.err.getMessage();
    };

    String bare = "request: 401: Unauthorized";
    String named = String.join(" and ", needs);
    java.util.function.Function<List<String>, String> unset = (names) -> ": the " + String.join(" and ", names)
        + (1 < names.size() ? " options are" : " option is") + " not set";
    if (credential.isEmpty()) {
      assertEquals(needs.isEmpty() ? bare : bare + unset.apply(needs), answer.apply(fhMap()));
      System.out.println("keyless: 401 names " + (needs.isEmpty() ? "no option" : named));
      if (1 < needs.size()) {
        List<String> set = needs.subList(1, needs.size());
        Map<String, Object> only = new LinkedHashMap<>();
        for (String name : set) {
          only.put(RunnerSupport.homeOf(name), "k1");
        }
        assertEquals(bare + unset.apply(needs.subList(0, 1)), answer.apply(only));
        System.out.println("keyless: 401 with " + String.join(" and ", set) + " set names " + needs.get(0));
      }
    }
    if (!needs.isEmpty()) {
      assertEquals(bare + ": auth is switched off for this client",
          answer.apply(fhMap("auth", null)));
      System.out.println("keyless: 401 with auth off says so");
    }
    Map<String, Object> keys = new LinkedHashMap<>();
    for (String name : needs.isEmpty() ? List.of("apikey") : needs) {
      keys.put(RunnerSupport.homeOf(name), "k1");
    }
    String keyed = answer.apply(keys);
    assertEquals(bare, keyed);
    System.out.println("keyless: 401 with a credential reads " + keyed);
    if (!credential.isEmpty()) {
      return;
    }

    // The caller's own header under the scheme's name, its first letter upper
    // case: where it went out, the refusal names no option.
    Map<String, Object> auth = scheme != null && Helpers.toMapAny(scheme.get("auth")) != null
        ? Helpers.toMapAny(scheme.get("auth")) : Helpers.toMapAny(options.get("auth"));
    if (auth == null) {
      auth = new LinkedHashMap<>();
    }
    // The config omits the name where it is the default.
    String lower = auth.get("name") instanceof String ? ((String) auth.get("name")).toLowerCase(Locale.ROOT)
        : needs.isEmpty() ? "" : "authorization";
    String where = auth.get("in") instanceof String && !"".equals(auth.get("in")) ? (String) auth.get("in") : "header";
    if (!"header".equals(where) || lower.isEmpty()) {
      System.out.println("keyless: 401 with the caller's own header: none, the scheme places no header");
      return;
    }
    String own = lower.substring(0, 1).toUpperCase(Locale.ROOT) + lower.substring(1);
    int sent = 0;
    int read = 0;
    int removed = 0;
    for (boolean off : new boolean[] {false, true}) {
      Map<String, Object> set = fhMap("headers", fhMap(own, "OWN01"));
      if (off) {
        set.put("auth", null);
      }
      String said = answer.apply(set);
      if ("OWN01".equals(given.get(lower))) {
        sent++;
        assertEquals(bare, said, own + " went out, yet the refusal reads: " + said);
        read++;
      } else {
        removed++;
        assertTrue(needs.isEmpty() || said.startsWith(bare + ": "), said);
      }
    }
    System.out.println("keyless: 401 with the caller's own header: sent " + sent + ", bare " + read
        + (0 < removed ? ", removed " + removed : ""));
  }
}
