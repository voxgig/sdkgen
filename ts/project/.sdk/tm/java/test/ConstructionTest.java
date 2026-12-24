package JAVAPACKAGE.sdktest;

// makeOptions over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, only a generated feature can be switched on, and an
// option set as sdkgen 4 set it is refused, naming how to set it now.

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
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.function.Function;
import java.util.function.Supplier;
import java.util.regex.Pattern;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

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

@SuppressWarnings({"unchecked"})
public class ConstructionTest {

  // The first scheme of this SDK where it places a credential, requiring each
  // option it binds, as a project that requires its credential declares it.
  static final Map<String, Object> PROBE_SCHEME = probeScheme();

  static Map<String, Object> probeScheme() {
    Object schemes = Config.makeConfig().get("schemes");
    if (!(schemes instanceof List) || ((List<Object>) schemes).isEmpty()) {
      return null;
    }
    Map<String, Object> first = Helpers.toMapAny(((List<Object>) schemes).get(0));
    List<String> ids = RunnerSupport.slotIds(first);
    if (null == first || !RunnerSupport.PLACING.contains(first.get("kind")) || ids.isEmpty()) {
      return null;
    }
    Map<String, Object> required = new LinkedHashMap<>(first);
    List<Object> paths = new ArrayList<>();
    for (String id : ids) {
      paths.add(RunnerSupport.pathOf(id));
    }
    required.put("credential", paths);
    return required;
  }

  // The probe's config, each key of `over` replacing the config's own.
  static Map<String, Object> config(Map<String, Object> over) {
    Map<String, Object> config = fhMap(
        "main", fhMap("name", "Probe"),
        "feature", fhMap("secrets", fhMap(), "test", fhMap()),
        "options", RunnerSupport.atPath(fhMap(
            "base", "https://{region}.api.example.test",
            "server", fhMap("variable", fhMap("region", "eu")))),
        "servers", List.of(
            fhMap("name", "production", "url", "https://{region}.api.example.test",
                "variables", fhMap("region", "eu")),
            fhMap("name", "sandbox", "url", "https://sandbox.example.test")));
    if (null != PROBE_SCHEME) {
      config.put("schemes", List.of(PROBE_SCHEME));
    }
    if (null != over) {
      config.putAll(over);
    }
    return config;
  }

  static Map<String, Object> construct(Map<String, Object> options) {
    return constructWith(options, null);
  }

  static Map<String, Object> constructWith(Map<String, Object> options, Map<String, Object> over) {
    return constructAt(RunnerSupport.atPath(options), over);
  }

  // Options already at this SDK's paths.
  static Map<String, Object> constructAt(Map<String, Object> options, Map<String, Object> over) {
    ProjectNameSDK client = ProjectNameSDK.testSDK(null, null);
    Utility utility = client.getUtility();
    Context ctx = utility.makeContext.apply(fhMap("options", options, "config", config(over)), null);
    ctx.client = client;
    ctx.utility = utility;
    return utility.makeOptions.apply(ctx);
  }

  static Map<String, Object> constructed(Map<String, Object> options) {
    return RunnerSupport.atHome(construct(options));
  }

  static void refused(Map<String, Object> options, String code, String... words) {
    refusedWith(options, null, code, words);
  }

  static void refusedWith(Map<String, Object> options, Map<String, Object> over, String code,
      String... words) {
    refusedAs(() -> constructWith(options, over), options, code, words);
  }

  // As refused, for options already at this SDK's paths.
  static void refusedAt(Map<String, Object> options, String code, String... words) {
    refusedAs(() -> constructAt(options, null), options, code, words);
  }

  static void refusedAs(Executable build, Map<String, Object> options, String code, String[] words) {
    SdkError err = assertThrows(SdkError.class, build, String.valueOf(options));
    assertEquals(code, err.code, err.getMessage());
    for (String word : words) {
      assertTrue(err.getMessage().contains(word), word + ": " + err.getMessage());
    }
  }

  // Options holding each map's keys, a later map's winning.
  static Map<String, Object> merged(Map<String, Object>... maps) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (Map<String, Object> m : maps) {
      out.putAll(m);
    }
    return out;
  }

  // The probe's config with the features this SDK generates.
  static Map<String, Object> sdkFeatures() {
    return fhMap("feature", Config.makeConfig().get("feature"));
  }

  static Map<String, Object> authOff() {
    return fhMap("auth", fhMap("active", false));
  }

  // Whether this SDK has an option, active.
  static boolean hasOption(String id) {
    OptionEntry entry = Option.OPTION.get(id);
    return null != entry && entry.active();
  }

  // Whether a caller can set an option: active, or one the SDK has no record of,
  // which a feature an extend instance carries reads from the feature map.
  static boolean settable(String id) {
    OptionEntry entry = Option.OPTION.get(id);
    return null == entry || entry.active();
  }

  static boolean extendRetired() {
    OptionEntry extend = Option.OPTION.get("extend");
    return null != extend && null != extend.retired();
  }

  static List<String> probeIds() {
    Assumptions.assumeTrue(null != PROBE_SCHEME,
        "no credential to require: this SDK's first scheme places none");
    return RunnerSupport.slotIds(PROBE_SCHEME);
  }

  static void says(Map<String, Object> options, String code, String text) {
    refused(options, code, "Probe: the " + text);
  }

  static Map<String, Object> feature(String name, Map<String, Object> opts) {
    return fhMap("feature", fhMap(name, opts));
  }

  @Test
  public void refusesAClientWithNoCredential() {
    List<String> ids = probeIds();
    List<String> paths = new ArrayList<>();
    for (String id : ids) {
      paths.add(RunnerSupport.pathOf(id));
    }
    refused(fhMap(), "auth_required",
        "set the " + String.join(" and ", paths) + (1 < paths.size() ? " options" : " option"),
        "only endpoints needing no credential, set " + RunnerSupport.pathOf("auth.active") + " to false");
    if (1 < ids.size()) {
      for (Object second : new Object[] {null, ""}) {
        refused(RunnerSupport.credential("k1", second), "auth_required",
            "set the " + paths.get(1) + " option,");
      }
      refused(RunnerSupport.credential(null, "p1"), "auth_required", "set the " + paths.get(0) + " option,");
    }
    if (hasOption("feature.secrets.active")) {
      refused(fhMap("feature", fhMap("secrets", fhMap("active", false))), "auth_required");
    }
    if (settable("feature.station.active")) {
      refused(fhMap("feature", fhMap("station", fhMap("active", false))), "auth_required");
    }
    refused(fhMap("clean", fhMap("values", List.of("credential"))), "auth_required",
        "requires a [redacted]");
  }

  @Test
  public void exemptions() {
    List<Map<String, Object>> cases = new ArrayList<>(List.of(authOff(),
        fhMap("test", fhMap("active", true))));
    if (hasOption("feature.test.active")) {
      cases.add(fhMap("feature", fhMap("test", fhMap("active", true))));
    }
    if (hasOption("feature.secrets.active")) {
      cases.add(fhMap("feature", fhMap("secrets", fhMap("active", true))));
    }
    if (null != PROBE_SCHEME) {
      cases.add(RunnerSupport.credential("k1", "s1"));
    }
    for (Map<String, Object> options : cases) {
      constructed(options);
    }
    assertEquals(false, RunnerSupport.walk(constructed(authOff()), "auth.active"));
  }

  // Station places the credential at the transport, as secrets does: generated,
  // or carried by an extend instance, which is how station adopts a client.
  @Test
  public void anActiveStationExemptsIt() {
    probeIds();
    Assumptions.assumeTrue(settable("feature.station.active"),
        "this SDK's project switches the station option off");
    Map<String, Object> on = fhMap("feature", fhMap("station", fhMap("active", true)));
    Map<String, Object> stationed = fhMap("feature", fhMap("secrets", fhMap(), "station", fhMap(),
        "test", fhMap()));
    constructWith(on, stationed);
    refusedWith(fhMap("feature", fhMap("station", fhMap("active", false))), stationed, "auth_required");
    refused(on, "feature_unknown", "no feature is named 'station'");
    if (!extendRetired()) {
      constructed(merged(on, fhMap("extend", List.of(new BaseFeature("station", "0.0.0", true)))));
    }
  }

  @Test
  public void namesAServer() {
    assertEquals("https://sandbox.example.test",
        constructed(merged(fhMap("server", fhMap("name", "sandbox")), authOff())).get("base"));
    assertEquals("https://eu.api.example.test",
        constructed(merged(fhMap("server", fhMap("name", "production")), authOff())).get("base"));
    assertEquals("http://localhost:9000", constructed(merged(fhMap("server", fhMap("name", "sandbox"),
        "base", "http://localhost:9000"), authOff())).get("base"));
    assertEquals("https://eu.api.example.test", constructed(authOff()).get("base"));
    assertEquals("https://us.api.example.test", constructed(merged(
        fhMap("server", fhMap("variable", fhMap("region", "us"))), authOff())).get("base"));
    assertEquals("sandbox", RunnerSupport.walk(
        constructed(merged(fhMap("server", fhMap("name", "sandbox")), authOff())), "server.name"));
    for (Map<String, Object> extra : List.of(fhMap(), fhMap("test", fhMap("active", true)))) {
      refused(merged(fhMap("server", fhMap("name", "prod")), extra, authOff()),
          "server_unknown", "'prod'", "production, sandbox");
    }
    refused(merged(fhMap("server", fhMap("name", 5)), authOff()), "options_invalid",
        RunnerSupport.pathOf("server.name"));
  }

  // A variable no one fills is refused, naming where to set it, and test mode fills it.
  @Test
  public void refusesAServerVariableItCannotFill() {
    Map<String, Object> over = fhMap("servers", List.of(fhMap("name", "edge",
        "url", "https://{zone}.edge.example.test", "variables", fhMap("zone", ""))));
    Map<String, Object> options = merged(fhMap("server", fhMap("name", "edge")), authOff());
    refusedWith(options, over, "server_var_required",
        "Probe: the server variable 'zone' is required: the API base URL is "
            + "'https://{zone}.edge.example.test'",
        "pass { " + RunnerSupport.pathOf("server.variable").replace(".", ": { ") + ": { zone: '...' } }");
    Map<String, Object> made = constructWith(merged(options, fhMap("test", fhMap("active", true))), over);
    assertEquals("https://test-zone.edge.example.test", RunnerSupport.atHome(made).get("base"));
  }

  // A variable no API declares, so the API's own server defaults cannot fill it.
  @Test
  public void aServerVariableMissingOrEmptyRefusesConstruction() {
    String base = "https://api.example.test/bot{zzvar}";
    for (Map<String, Object> variable : List.of(fhMap(), fhMap("zzvar", ""))) {
      SdkError err = assertThrows(SdkError.class, () -> new ProjectNameSDK(RunnerSupport.atPath(fhMap(
          "base", base, "auth", fhMap("active", false), "server", fhMap("variable", variable)))));
      assertEquals("server_var_required", err.code, err.getMessage());
      assertTrue(err.getMessage().contains("the server variable 'zzvar' is required"), err.getMessage());
      assertTrue(err.getMessage().contains(base), err.getMessage());
    }
  }

  // The refusal is cleaned: a credential in the base URL is masked.
  @Test
  public void aServerVariableRefusalIsCleaned() {
    String base = "https://user:s3cretpw@api.example.test/bot{zzvar}";
    SdkError err = assertThrows(SdkError.class, () -> new ProjectNameSDK(RunnerSupport.atPath(
        fhMap("base", base, "auth", fhMap("active", false), "clean", fhMap("values", List.of("s3cretpw"))))));
    assertEquals("server_var_required", err.code, err.getMessage());
    assertTrue(err.getMessage().contains("the server variable 'zzvar' is required"), err.getMessage());
    assertTrue(err.getMessage().contains("https://user:[redacted]@"), err.getMessage());
    assertFalse(err.getMessage().contains("s3cretpw"), err.getMessage());
  }

  @Test
  public void refusesAFeatureTheSdkDoesNotGenerate() {
    refused(merged(fhMap("feature", fhMap("nosuch", fhMap("active", true))), authOff()), "feature_unknown",
        "no feature is named 'nosuch'", "the SDK generates secrets, test");
    refused(merged(fhMap("feature", List.of(fhMap("name", "nosuch", "active", true))), authOff()),
        "feature_unknown", "'nosuch'");
    refused(fhMap("feature", fhMap("nosuch", fhMap("active", true), "secrets", fhMap("active", true))),
        "feature_unknown", "'nosuch'");
    refused(merged(fhMap("clean", fhMap("values", List.of("nosuch")),
        "feature", fhMap("nosuch", fhMap("active", true))), authOff()),
        "feature_unknown", "no feature is named '[redacted]'");
    constructed(merged(fhMap("feature", fhMap("nosuch", fhMap("active", false))), authOff()));
    constructed(merged(fhMap("feature", fhMap("nosuch", fhMap())), authOff()));
    // Where this SDK retires extend, no instance can carry the name.
    OptionEntry extend = Option.OPTION.get("extend");
    if (null == extend || null == extend.retired()) {
      constructed(merged(fhMap("feature", fhMap("nosuch", fhMap("active", true)),
          "extend", List.of(new BaseFeature("nosuch", "0.0.1", false))), authOff()));
    }
  }

  // The struct port's message, cleaned: the credential it quotes is masked.
  @Test
  public void refusesAnInvalidOption() {
    String secret = "INVALID-k1j2h3";
    SdkError err = assertThrows(SdkError.class,
        () -> construct(fhMap("clean", fhMap("values", List.of(secret)), "headers", secret)));
    assertEquals("options_invalid", err.code, err.getMessage());
    assertTrue(err.getMessage().contains(RunnerSupport.pathOf("headers")), err.getMessage());
    assertFalse(err.getMessage().contains(secret), err.getMessage());
  }

  // Every option a caller set as sdkgen 4 set it is refused before validation,
  // naming how to set it now.
  @Test
  public void aMovedOptionNamesItsPathNow() {
    says(fhMap("prefix", "/v1"), "option_moved",
        "prefix option has moved: set " + RunnerSupport.pathOf("path.prefix") + " instead");
    says(fhMap("suffix", ".json"), "option_moved",
        "suffix option has moved: set " + RunnerSupport.pathOf("path.suffix") + " instead");
    says(fhMap("maxBuffer", 10), "option_moved",
        "maxBuffer option has moved: set " + RunnerSupport.pathOf("limit.buffer") + " instead");
    says(fhMap("server", "sandbox"), "option_moved",
        "server option has moved: set " + RunnerSupport.pathOf("server.name") + " instead");
    says(fhMap("server", fhMap("region", "us")), "option_moved",
        "server option has moved: set " + RunnerSupport.pathOf("server.variable") + " instead");
  }

  @Test
  public void aFeatureOptionAtItsSourceKeyNamesItsPathNow() {
    int moved = 0;
    if (hasOption("feature.retry.count")) {
      for (Object given : List.of(fhMap("retry", fhMap("active", true, "retries", 3)),
          List.of(fhMap("name", "retry", "active", true, "retries", 3)))) {
        says(fhMap("feature", given), "option_moved", "feature.retry.retries option has moved: set "
            + RunnerSupport.pathOf("feature.retry.count") + " instead");
      }
      says(feature("retry", fhMap("maxDelay", 9)), "option_moved",
          "feature.retry.maxDelay option has moved: set "
              + RunnerSupport.pathOf("feature.retry.delay.max") + " instead");
      moved++;
    }
    if (hasOption("feature.proxy.bypass")) {
      says(feature("proxy", fhMap("noProxy", List.of("x"))), "option_moved",
          "feature.proxy.noProxy option has moved: set " + RunnerSupport.pathOf("feature.proxy.bypass")
              + " instead");
      moved++;
    }
    if (hasOption("feature.binary.size.max")) {
      says(feature("binary", fhMap("maxBytes", 9)), "option_moved",
          "feature.binary.maxBytes option has moved: set " + RunnerSupport.pathOf("feature.binary.size.max")
              + " instead");
      moved++;
    }
    if (hasOption("feature.test.net.fail.times")) {
      says(feature("test", fhMap("net", fhMap("failTimes", 1))), "option_moved",
          "feature.test.net.failTimes option has moved: set "
              + RunnerSupport.pathOf("feature.test.net.fail.times") + " instead");
      moved++;
    }
    Assumptions.assumeTrue(0 < moved, "this SDK generates none of the features whose options moved");
  }

  @Test
  public void aSecretsCredentialMovedToTheClientOptionsNamesIt() {
    Assumptions.assumeTrue(hasOption("refresh"), "this SDK does not generate the secrets feature");
    Function<Object[], Map<String, Object>> exchange = (kv) ->
        feature("secrets", fhMap("exchange", fhMap(kv[0], kv[1])));
    says(exchange.apply(new Object[] {"refresh", "r1"}), "option_moved",
        "feature.secrets.exchange.refresh option has moved: set " + RunnerSupport.pathOf("refresh")
            + " instead");
    says(exchange.apply(new Object[] {"clientid", "c1"}), "option_moved",
        "feature.secrets.exchange.clientid option has moved: set " + RunnerSupport.pathOf("client.id")
            + " instead");
    says(exchange.apply(new Object[] {"clientsecret", "c1"}), "option_moved",
        "feature.secrets.exchange.clientsecret option has moved: set "
            + RunnerSupport.pathOf("client.secret") + " instead");
    says(exchange.apply(new Object[] {"scope", "s"}), "option_moved",
        "feature.secrets.exchange.scope option has moved: set " + RunnerSupport.pathOf("client.scope")
            + " instead");
  }

  // A former path that several options list names each of them.
  @Test
  public void aFormerPathTwoOptionsListNamesEach() {
    Map<String, List<String>> listed = new TreeMap<>();
    for (Map.Entry<String, OptionEntry> e : Option.OPTION.entrySet()) {
      OptionEntry entry = e.getValue();
      if (!entry.active() || entry.path().startsWith("feature.") || entry.path().startsWith("utility.")) {
        continue;
      }
      for (String was : entry.was()) {
        listed.computeIfAbsent(was, (k) -> new ArrayList<>()).add(e.getKey());
      }
    }
    String was = null;
    for (Map.Entry<String, List<String>> e : listed.entrySet()) {
      if (null == was && 1 < e.getValue().size()) {
        was = e.getKey();
      }
    }
    Assumptions.assumeTrue(null != was, "no former path of this SDK names two options");
    final String at = was;
    SdkError err = assertThrows(SdkError.class, () -> construct(fhMap(at, "k1")));
    assertEquals("option_moved", err.code, err.getMessage());
    assertTrue(err.getMessage().contains("the " + at + " option has moved: set "), err.getMessage());
    for (String id : listed.get(at)) {
      assertTrue(err.getMessage().contains(RunnerSupport.pathOf(id)) && err.getMessage().contains(" or "),
          id + ": " + err.getMessage());
    }
    System.out.println("moved: " + err.getMessage());
  }

  // The reason is the table's: an option at its own path, or at a former path
  // no active option lists, with the reason of the first in slot order.
  @Test
  public void aCredentialOptionNoSchemeReadsIsRefusedAsUnused() {
    List<OptionEntry> ordered = new ArrayList<>(Option.OPTION.values());
    ordered.sort((a, b) -> Integer.compare(a.slot(), b.slot()));
    Map<String, Boolean> listed = new LinkedHashMap<>();
    for (OptionEntry entry : ordered) {
      for (String was : entry.was()) {
        listed.merge(was, entry.active(), Boolean::logicalOr);
      }
    }
    Map<String, String> unused = new TreeMap<>();
    for (OptionEntry entry : ordered) {
      if (null == entry.unused()) {
        continue;
      }
      List<String> paths = new ArrayList<>(List.of(entry.path()));
      paths.addAll(entry.was());
      for (String at : paths) {
        if (!unused.containsKey(at) && !listed.getOrDefault(at, false)) {
          unused.put(at, entry.unused());
        }
      }
    }
    Assumptions.assumeFalse(unused.isEmpty(), "this SDK's option table marks no option unused");
    for (Map.Entry<String, String> e : unused.entrySet()) {
      Map<String, Object> options = new LinkedHashMap<>();
      RunnerSupport.place(options, e.getKey(), "K");
      refusedAt(options, "option_unused", "Probe: the " + e.getKey() + " option is not used: " + e.getValue());
    }
    System.out.println("unused: " + unused.size() + " path(s) refused");
  }

  // At its own path, which stays where it was when the option above it moved.
  @Test
  public void aRetiredOptionIsRefusedWithItsReason() {
    Map<String, OptionEntry> retired = new TreeMap<>();
    for (Map.Entry<String, OptionEntry> e : Option.OPTION.entrySet()) {
      if (null != e.getValue().retired()) {
        retired.put(e.getKey(), e.getValue());
      }
    }
    Assumptions.assumeFalse(retired.isEmpty(), "this SDK's option table retires no option");
    for (OptionEntry entry : retired.values()) {
      Map<String, Object> options = new LinkedHashMap<>();
      RunnerSupport.place(options, entry.path(), "K");
      refusedAt(options, "option_retired",
          "Probe: the " + entry.path() + " option is retired: " + entry.retired());
    }
    System.out.println("retired: " + retired.size() + " option(s) refused");
  }

  @Test
  public void anOptionOfItsFormerTypeIsRefusedShowingTheTypeNow() {
    says(fhMap("auth", null), "option_retyped",
        RunnerSupport.pathOf("auth") + " option is a map now: pass { active: false } in place of null");
    says(fhMap("allow", fhMap("method", "GET,POST")), "option_retyped",
        RunnerSupport.pathOf("allow.method") + " option is a list now: pass ['GET', 'POST'] in place of 'GET,POST'");
    says(fhMap("allow", fhMap("op", "load,list")), "option_retyped",
        RunnerSupport.pathOf("allow.op") + " option is a list now: pass ['load', 'list'] in place of 'load,list'");
    says(fhMap("clean", fhMap("keys", "key,secret")), "option_retyped",
        RunnerSupport.pathOf("clean.keys") + " option is a list now: pass ['key', 'secret'] in place of 'key,secret'");
    says(fhMap("clean", fhMap("values", "one,two")), "option_retyped",
        RunnerSupport.pathOf("clean.values") + " option is a list now: pass ['one', 'two'] in place of 'one,two'");
    says(fhMap("clean", fhMap("hint", "2")), "option_retyped",
        RunnerSupport.pathOf("clean.hint") + " option is an integer now: pass 2 in place of '2'");
    says(fhMap("clean", fhMap("min", "4")), "option_retyped",
        RunnerSupport.pathOf("clean.min") + " option is an integer now: pass 4 in place of '4'");
    if (hasOption("feature.netsim.latency")) {
      says(feature("netsim", fhMap("latency", 20)), "option_retyped",
          RunnerSupport.pathOf("feature.netsim.latency")
              + " option is a map now: pass { min: 20, max: 20 } in place of 20");
    }
    if (hasOption("feature.test.net.latency")) {
      says(feature("test", fhMap("net", fhMap("latency", 20))), "option_retyped",
          RunnerSupport.pathOf("feature.test.net.latency")
              + " option is a map now: pass { min: 20, max: 20 } in place of 20");
    }
    if (hasOption("feature.proxy.bypass")) {
      says(feature("proxy", fhMap("bypass", "localhost")), "option_retyped",
          RunnerSupport.pathOf("feature.proxy.bypass")
              + " option is a list now: pass ['localhost', '.internal'] in place of 'localhost,.internal'");
    }
  }

  @Test
  public void theFormNowConstructs() {
    Map<String, Object> features = new LinkedHashMap<>();
    if (hasOption("feature.retry.count")) {
      features.put("retry", fhMap("active", true, "count", 3, "delay", fhMap("max", 9)));
    }
    if (hasOption("feature.netsim.latency")) {
      features.put("netsim", fhMap("latency", fhMap("min", 1, "max", 2)));
    }
    if (hasOption("feature.proxy.bypass")) {
      features.put("proxy", fhMap("bypass", List.of("localhost")));
    }
    Map<String, Object> given = merged(authOff(), fhMap(
        "path", fhMap("prefix", "/v1"), "limit", fhMap("buffer", 10),
        "allow", fhMap("method", List.of("get")),
        "clean", fhMap("keys", List.of("key"), "hint", 2, "min", 4),
        "feature", features));
    Map<String, Object> opts = RunnerSupport.atHome(constructWith(given, sdkFeatures()));
    assertEquals("/v1", RunnerSupport.walk(opts, "path.prefix"), String.valueOf(opts));
    assertEquals(List.of("get"), RunnerSupport.walk(opts, "allow.method"), String.valueOf(opts));
    if (hasOption("feature.netsim.latency")) {
      assertEquals(fhMap("min", 1, "max", 2), RunnerSupport.walk(opts, "feature.netsim.latency"));
    }
  }

  @Test
  public void aValueTheSpecDoesNotAdmitIsInvalid() {
    if (hasOption("extend")) {
      refused(fhMap("extend", "x"), "options_invalid", RunnerSupport.pathOf("extend"));
    }
    refused(fhMap("nosuch", "x"), "options_invalid", "Unexpected keys at field <root>: nosuch");
  }

  @Test
  public void testActiveSwitchesTheTestFeatureOn() {
    Assumptions.assumeTrue(hasOption("feature.test.active"), "this SDK does not generate the test feature");
    assertEquals(true, RunnerSupport.walk(constructed(fhMap("test", fhMap("active", true))),
        "feature.test.active"));
  }

  // A list option replaces the default whole: a merge by index would keep the
  // default's tail.
  @Test
  public void aListReplacesItsDefault() {
    assertEquals(List.of("get"), RunnerSupport.walk(
        constructed(merged(authOff(), fhMap("allow", fhMap("method", List.of("get"))))), "allow.method"));
    assertEquals(List.of("k"), RunnerSupport.walk(
        constructed(merged(authOff(), fhMap("clean", fhMap("keys", List.of("k"))))), "clean.keys"));
    assertEquals(List.of("GET", "PUT", "POST", "PATCH", "DELETE", "OPTIONS"),
        RunnerSupport.walk(constructed(authOff()), "allow.method"));
    if (hasOption("feature.retry.statuses")) {
      Map<String, Object> opts = RunnerSupport.atHome(constructWith(merged(authOff(), fhMap("feature",
          fhMap("retry", fhMap("active", true, "statuses", List.of(503))))), sdkFeatures()));
      assertEquals(List.of(503), RunnerSupport.walk(opts, "feature.retry.statuses"));
    }
    Map<String, Object> over = fhMap("options", RunnerSupport.atPath(fhMap(
        "allow", fhMap("method", List.of("GET", "POST", "PUT")))));
    assertEquals(List.of("DELETE"), RunnerSupport.walk(RunnerSupport.atHome(constructWith(merged(authOff(),
        fhMap("allow", fhMap("method", List.of("DELETE")))), over)), "allow.method"));
    assertEquals(List.of("GET", "POST", "PUT"), RunnerSupport.walk(RunnerSupport.atHome(
        constructWith(authOff(), over)), "allow.method"));
  }

  // Each map an option with a default sits in: an empty one is filled, and a
  // value of another kind is refused, never replaced by the defaults. So is one
  // in place of the feature map that test mode switches the mock on in.
  @Test
  public void refusesAValueGivenWhereAnOptionTakesAMap() {
    List<OptionEntry> typed = Option.OPTION.values().stream()
        .filter((entry) -> entry.active() && null != entry.dflt()).toList();
    TreeMap<String, Boolean> maps = new TreeMap<>();
    for (OptionEntry entry : typed) {
      String[] keys = entry.path().split("\\.");
      for (int i = 1; i < keys.length; i++) {
        maps.put(String.join(".", java.util.Arrays.copyOfRange(keys, 0, i)), true);
      }
    }
    assertFalse(maps.isEmpty(), "this SDK's table has no option with a default inside a map");

    for (String path : maps.keySet()) {
      Map<String, Object> given = new LinkedHashMap<>();
      RunnerSupport.place(given, path, new LinkedHashMap<String, Object>());
      RunnerSupport.place(given, RunnerSupport.pathOf("auth.active"), false);
      Map<String, Object> out = constructAt(given, null);
      for (OptionEntry entry : typed) {
        if (entry.path().startsWith(path + ".")) {
          assertEquals(entry.dflt(), RunnerSupport.walk(out, entry.path()), entry.path());
        }
      }
    }

    List<Map<String, Object>> cases = new ArrayList<>();
    for (String path : maps.keySet()) {
      for (Object value : List.of(123, "x")) {
        Map<String, Object> opts = new LinkedHashMap<>();
        RunnerSupport.place(opts, path, value);
        cases.add(opts);
      }
    }
    for (String path : List.of(Option.OPTION.get("feature").path(), RunnerSupport.pathOf("feature.test"))) {
      Map<String, Object> opts = new LinkedHashMap<>();
      RunnerSupport.place(opts, path, 5);
      RunnerSupport.place(opts, Option.OPTION.get("test.active").path(), true);
      cases.add(opts);
    }
    for (Map<String, Object> opts : cases) {
      refusedAt(opts, "options_invalid");
    }
    System.out.println("construction: refused " + cases.size() + " value(s) given where a map is expected");
  }

  static String where(Map<String, Object> scheme) {
    Map<String, Object> auth = Helpers.toMapAny(scheme.get("auth"));
    Object in = null == auth ? null : auth.get("in");
    return in instanceof String && !"".equals(in) ? (String) in : "header";
  }

  // Each scheme that places a credential where the primary does sends it from
  // the options its slots bind, as the scheme's kind writes it.
  @Test
  public void aCredentialIsSentThroughItsBinding() {
    Object list = Config.makeConfig().get("schemes");
    List<Object> schemes = list instanceof List ? (List<Object>) list : List.of();
    List<String> kinds = new ArrayList<>();
    for (int i = 0; i < schemes.size(); i++) {
      Map<String, Object> s = Helpers.toMapAny(schemes.get(i));
      if (!RunnerSupport.PLACING.contains(s.get("kind"))
          || !where(s).equals(where(Helpers.toMapAny(schemes.get(0))))) {
        continue;
      }
      Map<String, Object> opts = RunnerSupport.schemeCredential(s, "k1", "s1");
      if (0 < i && s.get("name") instanceof String name && !name.isEmpty()) {
        opts.put("auth", fhMap("scheme", name));
      }
      ProjectNameSDK client = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(opts));
      Map<String, Object> fetchdef = client.prepare(fhMap("path", "/"));
      Map<String, Object> auth = Helpers.toMapAny(
          RunnerSupport.walk(client.options(), RunnerSupport.pathOf("auth")));
      String name = null != auth && auth.get("name") instanceof String n ? n : "";
      // The config omits the name where it is the default.
      if (name.isEmpty() && "header".equals(where(s))) {
        name = "authorization";
      }
      String prefix = null != auth && auth.get("prefix") instanceof String p ? p : "";
      String value = "basic".equals(s.get("kind"))
          ? Base64.getEncoder().encodeToString("k1:s1".getBytes(StandardCharsets.UTF_8)) : "k1";
      if (!prefix.isEmpty() && "header".equals(where(s))) {
        value = prefix + " " + value;
      }
      String got = "";
      if ("query".equals(where(s))) {
        String query = URI.create(String.valueOf(fetchdef.get("url"))).getRawQuery();
        for (String pair : null == query ? new String[0] : query.split("&")) {
          String[] kv = pair.split("=", 2);
          if (name.equals(URLDecoder.decode(kv[0], StandardCharsets.UTF_8)) && 2 == kv.length) {
            got = URLDecoder.decode(kv[1], StandardCharsets.UTF_8);
          }
        }
      }
      else if ("cookie".equals(where(s))) {
        Object cookie = Helpers.toMapAny(fetchdef.get("headers")).get("cookie");
        for (String piece : String.valueOf(cookie).split(";")) {
          String[] kv = piece.trim().split("=", 2);
          if (name.equals(kv[0]) && 2 == kv.length) {
            got = kv[1];
          }
        }
      }
      else {
        for (Map.Entry<String, Object> header : Helpers.toMapAny(fetchdef.get("headers")).entrySet()) {
          if (header.getKey().equalsIgnoreCase(name)) {
            got = String.valueOf(header.getValue());
          }
        }
      }
      assertEquals(value, got, s.get("name") + " (" + s.get("kind") + ") at " + where(s) + " " + name);
      kinds.add(String.valueOf(s.get("kind")));
    }
    Assumptions.assumeTrue(!kinds.isEmpty(), "no scheme of this SDK places a credential");
    System.out.println("binding: a credential sent through " + String.join(", ", kinds));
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

  // Whether the config itself sets a credential the first scheme reads.
  static boolean keylessConfigured(Map<String, Object> options, Map<String, Object> scheme) {
    for (String id : RunnerSupport.slotIds(scheme)) {
      Object value = RunnerSupport.walk(options, RunnerSupport.homeOf(RunnerSupport.pathOf(id)));
      if (value instanceof String && !"".equals(value)) {
        return true;
      }
    }
    return false;
  }

  static Map<String, Object> firstScheme(Map<String, Object> config) {
    Object list = config.get("schemes");
    return list instanceof List && !((List<Object>) list).isEmpty()
        ? Helpers.toMapAny(((List<Object>) list).get(0)) : null;
  }

  // A client built with no credential, outside test mode, as this SDK's config
  // describes it: created, with its one request carrying none, unless the
  // project requires the credential, when construction is refused.
  @Test
  public void keyless() {
    Map<String, Object> config = Config.makeConfig();
    Map<String, Object> options = configured(config);
    Map<String, Object> scheme = firstScheme(config);
    List<String> required = keylessNames(scheme, config, "credential");
    Map<String, Object> auth = scheme != null && Helpers.toMapAny(scheme.get("auth")) != null
        ? Helpers.toMapAny(scheme.get("auth")) : Helpers.toMapAny(options.get("auth"));
    if (auth == null) {
      auth = new LinkedHashMap<>();
    }
    Assumptions.assumeFalse(scheme != null && "hmac".equals(scheme.get("kind")),
        "keyless: skipped, the first scheme signs, which the hmac feature does");
    Assumptions.assumeFalse(keylessConfigured(options, scheme),
        "keyless: skipped, this SDK's config sets a credential");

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

    if (!required.isEmpty()) {
      SdkError err = assertThrows(SdkError.class, () -> new ProjectNameSDK(RunnerSupport.atPath(opts)));
      assertEquals("auth_required", err.code, err.getMessage());
      List<String> names = new ArrayList<>(required);
      names.add("set " + RunnerSupport.pathOf("auth.active") + " to false");
      for (String name : names) {
        assertTrue(err.getMessage().contains(name), name + ": " + err.getMessage());
      }
      assertEquals(0, sent.size(), "a refused client sent a request");
      System.out.println("keyless: refused without " + String.join(", ", required));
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

  // The client reads its options once, from a map of its own that options()
  // copies: a write into its options, at any depth, or a new map assigned
  // there, changes no request.
  @Test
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
        "auth", fhMap("active", false), "headers", fhMap("x-probe-a", "1"),
        "utility", fhMap("fetcher", fetcher))));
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
    Object held = Option.walk(client.options(), RunnerSupport.pathOf("headers"));
    List<String> heldProbes = new ArrayList<>();
    for (Object name : ((Map<String, Object>) held).keySet()) {
      if (String.valueOf(name).startsWith("x-probe-")) {
        heldProbes.add(String.valueOf(name));
      }
    }
    assertEquals(List.of("x-probe-a"), heldProbes);
    assertEquals(KEYLESS_BASE, Option.walk(client.options(), RunnerSupport.pathOf("base")));
  }

  // The keyless client's request answered 401, through the steps an operation
  // takes from its point to its response: the error names the options the
  // scheme takes that the client has not set, and only those. With auth
  // switched off it says that, and with a credential it reads as it always has.
  @Test
  public void keyless401() {
    Map<String, Object> config = Config.makeConfig();
    Map<String, Object> options = configured(config);
    Map<String, Object> scheme = firstScheme(config);
    List<String> required = keylessNames(scheme, config, "credential");
    List<String> needs = keylessNames(scheme, config, "needs");
    Assumptions.assumeFalse(scheme != null && "hmac".equals(scheme.get("kind")),
        "keyless: skipped, the first scheme signs, which the hmac feature does");
    Assumptions.assumeFalse(keylessConfigured(options, scheme),
        "keyless: skipped, this SDK's config sets a credential");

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
    Function<List<String>, String> unset = (names) -> ": the " + String.join(" and ", names)
        + (1 < names.size() ? " options are" : " option is") + " not set";
    if (required.isEmpty()) {
      assertEquals(needs.isEmpty() ? bare : bare + unset.apply(needs), answer.apply(fhMap()));
      System.out.println("keyless: 401 names " + (needs.isEmpty() ? "no option" : named));
      if (1 < needs.size()) {
        List<String> set = needs.subList(1, needs.size());
        Map<String, Object> only = new LinkedHashMap<>();
        for (String name : set) {
          RunnerSupport.place(only, RunnerSupport.homeOf(name), "k1");
        }
        assertEquals(bare + unset.apply(needs.subList(0, 1)), answer.apply(only));
        System.out.println("keyless: 401 with " + String.join(" and ", set) + " set names " + needs.get(0));
      }
    }
    if (!needs.isEmpty()) {
      assertEquals(bare + ": auth is switched off for this client",
          answer.apply(fhMap("auth", fhMap("active", false))));
      System.out.println("keyless: 401 with auth off says so");
    }
    Map<String, Object> keys = RunnerSupport.credential("k1");
    if (!needs.isEmpty()) {
      keys = new LinkedHashMap<>();
      for (String name : needs) {
        RunnerSupport.place(keys, RunnerSupport.homeOf(name), "k1");
      }
    }
    String keyed = answer.apply(keys);
    assertEquals(bare, keyed);
    System.out.println("keyless: 401 with a credential reads " + keyed);
    // Station places the credential after the auth step, which leaves no mark.
    Map<String, Object> generated = Helpers.toMapAny(config.get("feature"));
    if (!extendRetired() && settable("feature.station.active")
        && (null == generated || !generated.containsKey("station"))) {
      assertEquals(bare, answer.apply(fhMap("feature", fhMap("station", fhMap("active", true)),
          "extend", List.of(new BaseFeature("station", "0.0.0", true)))));
      System.out.println("keyless: 401 with station active reads bare");
    }
    if (!required.isEmpty()) {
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
        set.put("auth", fhMap("active", false));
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
