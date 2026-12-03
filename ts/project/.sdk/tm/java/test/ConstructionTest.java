package JAVAPACKAGE.sdktest;

// makeOptions over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import static JAVAPACKAGE.sdktest.FeatureHarness.fhMap;

import java.util.List;
import java.util.Map;

import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Context;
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
}
