package JAVAPACKAGE.sdktest;

// makeOptions over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import static JAVAPACKAGE.sdktest.FeatureHarness.fhMap;

import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Supplier;
import java.util.regex.Pattern;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.BaseFeature;

public class ConstructionTest {

  static Map<String, Object> config() {
    return fhMap(
        "main", fhMap("name", "Probe"),
        "feature", fhMap("secrets", fhMap(), "test", fhMap()),
        "options", fhMap(
            "base", "https://{region}.api.example.test",
            "server", fhMap("region", "eu")),
        "servers", List.of(
            fhMap("name", "production", "url", "https://{region}.api.example.test",
                "variables", fhMap("region", "eu")),
            fhMap("name", "sandbox", "url", "https://sandbox.example.test")),
        "credential", List.of("apikey", "secret"));
  }

  static Map<String, Object> construct(Map<String, Object> options) {
    ProjectNameSDK client = ProjectNameSDK.testSDK(null, null);
    Utility utility = client.getUtility();
    Context ctx = utility.makeContext.apply(fhMap("options", options, "config", config()), null);
    ctx.client = client;
    ctx.utility = utility;
    return utility.makeOptions.apply(ctx);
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
    refused(fhMap(), "auth_required", "apikey and secret options", "options.put(\"auth\", null)");
    refused(fhMap("apikey", "k1"), "auth_required", "the secret option");
    refused(fhMap("apikey", "k1", "secret", ""), "auth_required", "the secret option");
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
    assertEquals("https://sandbox.example.test",
        construct(fhMap("auth", null, "server", "sandbox")).get("base"));
    assertEquals("https://eu.api.example.test",
        construct(fhMap("auth", null, "server", "production")).get("base"));
    assertEquals("http://localhost:9000",
        construct(fhMap("auth", null, "server", "sandbox", "base", "http://localhost:9000")).get("base"));
    assertEquals("https://eu.api.example.test", construct(fhMap("auth", null)).get("base"));
    assertEquals("https://us.api.example.test",
        construct(fhMap("auth", null, "server", fhMap("region", "us"))).get("base"));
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
    construct(fhMap("auth", null, "feature", fhMap("nosuch", fhMap("active", true)),
        "extend", List.of(new BaseFeature("nosuch", "0.0.1", false))));
  }

  // A base of its own, so the client takes the first scheme, not a server's.
  static final String KEYLESS_BASE = "https://keyless.example.test";

  // A client built with no credential, outside test mode, as this SDK's config
  // describes it: created, with its one request carrying none, unless the
  // project requires the credential, when construction is refused.
  @Test
  @SuppressWarnings("unchecked")
  public void keyless() {
    Map<String, Object> config = Config.makeConfig();
    Map<String, Object> options = Helpers.toMapAny(config.get("options"));
    if (options == null) {
      options = new LinkedHashMap<>();
    }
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
      SdkError err = assertThrows(SdkError.class, () -> new ProjectNameSDK(opts));
      assertEquals("auth_required", err.code, err.getMessage());
      for (String name : credential) {
        assertTrue(err.getMessage().contains(name), name + ": " + err.getMessage());
      }
      assertTrue(err.getMessage().contains("options.put(\"auth\", null)"), err.getMessage());
      assertEquals(0, sent.size(), "a refused client sent a request");
      System.out.println("keyless: refused without " + String.join(", ", credential));
      return;
    }

    Map<String, Object> res = new ProjectNameSDK(opts).direct(fhMap("path", "/keyless", "method", "GET"));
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
}
