package JAVAPACKAGE.sdktest;

// makeOptions over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, only a generated feature can be switched on, and an
// option set as sdkgen 4 set it is refused, naming how to set it now.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import static JAVAPACKAGE.sdktest.FeatureHarness.fhMap;

import java.lang.reflect.Modifier;
import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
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

  // The first of the servers the tests declare, by the name this SDK's own has
  // where it requires one.
  static final String NAMED = Option.OPTION.get("server.name").example() instanceof String name
      ? name : "production";

  // The probe's config, each key of `over` replacing the config's own.
  static Map<String, Object> config(Map<String, Object> over) {
    Map<String, Object> config = fhMap(
        "main", fhMap("name", "Probe"),
        "feature", fhMap("secrets", fhMap(), "test", fhMap()),
        "options", RunnerSupport.atPath(fhMap(
            "base", "https://{region}.api.example.test",
            "server", fhMap("variable", fhMap("region", "eu")))),
        "servers", List.of(
            fhMap("name", NAMED, "url", "https://{region}.api.example.test",
                "variables", fhMap("region", "eu")),
            fhMap("name", "sandbox", "url", "https://sandbox.example.test")));
    if (null != PROBE_SCHEME) {
      config.put("credential", PROBE_SCHEME.get("credential"));
    }
    if (null != over) {
      config.putAll(over);
    }
    return config;
  }

  static Map<String, Object> construct(Map<String, Object> options) {
    return constructWith(options, null);
  }

  // A base or a scheme filled in here would replace the config's.
  static Map<String, Object> constructWith(Map<String, Object> options, Map<String, Object> over) {
    return constructAt(RunnerSupport.filled(RunnerSupport.asGiven(options),
        RunnerSupport.pathOf("base"), RunnerSupport.pathOf("auth.scheme")), over);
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

  // Whether an option is refused as moved at a former path: a project's own list
  // of them may leave one out.
  static boolean movedFrom(String id, String was) {
    OptionEntry entry = Option.OPTION.get(id);
    return hasOption(id) && (entry.was().contains(was) || null != entry.earlier()
        && was.equals(entry.earlier().at()) && "option_moved".equals(entry.earlier().code()));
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

  // An option set at a former path that this SDK lists is refused, naming its
  // path now: 1, else 0.
  static int moved(Map<String, Object> options, String was, String id) {
    if (!movedFrom(id, was)) {
      return 0;
    }
    says(options, "option_moved", was + " option has moved: set " + RunnerSupport.pathOf(id) + " instead");
    return 1;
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
    assertEquals("station", resolver(RunnerSupport.atPath(on)));
    assertNull(resolver(RunnerSupport.atPath(fhMap("feature", fhMap("station", fhMap("active", false))))));
  }

  @Test
  public void namesAServer() {
    assertEquals("https://sandbox.example.test",
        constructed(merged(fhMap("server", fhMap("name", "sandbox")), authOff())).get("base"));
    assertEquals("https://eu.api.example.test",
        constructed(merged(fhMap("server", fhMap("name", NAMED)), authOff())).get("base"));
    assertEquals("http://localhost:9000", constructed(merged(fhMap("server", fhMap("name", "sandbox"),
        "base", "http://localhost:9000"), authOff())).get("base"));
    assertEquals("https://eu.api.example.test", constructed(authOff()).get("base"));
    assertEquals("https://us.api.example.test", constructed(merged(
        fhMap("server", fhMap("variable", fhMap("region", "us"))), authOff())).get("base"));
    assertEquals("sandbox", RunnerSupport.walk(
        constructed(merged(fhMap("server", fhMap("name", "sandbox")), authOff())), "server.name"));
    for (Map<String, Object> extra : List.of(fhMap(), fhMap("test", fhMap("active", true)))) {
      refused(merged(fhMap("server", fhMap("name", "prod")), extra, authOff()),
          "server_unknown", "'prod'", NAMED + ", sandbox");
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

  // Options for a live client that turns each of these features on.
  static Map<String, Object> turningOn(List<String> names) {
    Map<String, Object> opts = RunnerSupport.asGiven(merged(fhMap("base", "https://required.example.test"),
        authOff()));
    for (String name : names) {
      RunnerSupport.place(opts, activePath(name), true);
    }
    return opts;
  }

  static String activePath(String name) {
    return RunnerSupport.pathOf("feature." + name + ".active");
  }

  // The config as a model that turns the feature on leaves it.
  static Map<String, Object> switchedOn(String name) {
    Map<String, Object> config = Config.makeConfig();
    String inside = RunnerSupport.pathOf("feature") + "." + name + ".";
    String path = activePath(name);
    RunnerSupport.place(config, path.startsWith(inside)
        ? "feature." + name + ".options." + path.substring(inside.length()) : "options." + path, true);
    return config;
  }

  static List<String> without(List<String> names, String name) {
    return names.stream().filter(each -> !each.equals(name)).toList();
  }

  // A client outside test mode has to set a required option, and one of a
  // feature's only where it turns the feature on, however it does.
  @Test
  public void aRequiredOption() {
    List<OptionEntry> required = Option.OPTION.values().stream().filter(OptionEntry::required)
        .sorted((a, b) -> Integer.compare(a.slot(), b.slot())).toList();
    Assumptions.assumeFalse(required.isEmpty(), "this SDK requires no option");

    // A test client is refused for none, and shows which start with no value.
    List<String> names = required.stream().map(OptionEntry::feature)
        .filter(name -> null != name && !"test".equals(name)).distinct().toList();
    Map<String, Object> testmode = turningOn(names);
    RunnerSupport.place(testmode, Option.OPTION.get("test.active").path(), true);
    Map<String, Object> held = constructAt(testmode, Config.makeConfig());
    List<OptionEntry> unset = required.stream().filter(entry -> {
      Object val = RunnerSupport.walk(held, entry.path());
      return null == val || "".equals(val);
    }).toList();
    Map<String, Object> plain = turningOn(List.of());
    RunnerSupport.place(plain, Option.OPTION.get("test.active").path(), true);
    Map<String, Object> starts = constructAt(plain, Config.makeConfig());
    List<String> own = names.stream()
        .filter(name -> Boolean.TRUE.equals(RunnerSupport.walk(starts, activePath(name)))).toList();

    int[] count = new int[2];
    Judge judge = (options, config, on) -> {
      OptionEntry want = unset.stream()
          .filter(entry -> null == entry.feature() || on.contains(entry.feature())).findFirst().orElse(null);
      if (null == want) {
        constructAt(options, config);
        count[1]++;
        return;
      }
      refusedAs(() -> constructAt(options, config), options, "option_required",
          new String[] {": the " + want.path() + " option is required"});
      count[0]++;
    };

    judge.of(turningOn(List.of()), Config.makeConfig(), own);
    for (String name : names) {
      List<String> others = without(own, name);
      List<String> with = new ArrayList<>(others);
      with.add(name);
      Map<String, Object> off = turningOn(List.of());
      RunnerSupport.place(off, activePath(name), false);
      judge.of(turningOn(List.of(name)), Config.makeConfig(), with);
      judge.of(turningOn(List.of()), switchedOn(name), with);
      judge.of(off, Config.makeConfig(), others);
      judge.of(off, switchedOn(name), others);
      if (activePath(name).equals(RunnerSupport.pathOf("feature") + "." + name + ".active")) {
        Map<String, Object> listed = turningOn(List.of());
        RunnerSupport.place(listed, RunnerSupport.pathOf("feature"),
            List.of(fhMap("name", name, "active", true)), true);
        judge.of(listed, Config.makeConfig(), with);
      }
    }
    System.out.println("required: refused " + count[0] + " client(s), created " + count[1]
        + " with its feature off");
  }

  // What a client of these options is refused for under a config, by the features it has on.
  private interface Judge {
    void of(Map<String, Object> options, Map<String, Object> config, List<String> on);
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
    int count = moved(fhMap("prefix", "/v1"), "prefix", "path.prefix")
        + moved(fhMap("suffix", ".json"), "suffix", "path.suffix")
        + moved(fhMap("maxBuffer", 10), "maxBuffer", "limit.buffer")
        + moved(fhMap("server", "sandbox"), "server", "server.name")
        + moved(fhMap("server", fhMap("region", "us")), "server", "server.variable");
    Assumptions.assumeTrue(0 < count, "this SDK lists no former path of these options");
  }

  @Test
  public void aFeatureOptionAtItsSourceKeyNamesItsPathNow() {
    int count = moved(feature("proxy", fhMap("noProxy", List.of("x"))), "feature.proxy.noProxy", "feature.proxy.bypass")
        + moved(feature("binary", fhMap("maxBytes", 9)), "feature.binary.maxBytes", "feature.binary.size.max")
        + moved(feature("retry", fhMap("maxDelay", 9)), "feature.retry.maxDelay", "feature.retry.delay.max")
        + moved(feature("test", fhMap("net", fhMap("failTimes", 1))),
            "feature.test.net.failTimes", "feature.test.net.fail.times");
    for (Object given : List.of(fhMap("retry", fhMap("active", true, "retries", 3)),
        List.of(fhMap("name", "retry", "active", true, "retries", 3)))) {
      count += moved(fhMap("feature", given), "feature.retry.retries", "feature.retry.count");
    }
    Assumptions.assumeTrue(0 < count, "this SDK lists no source key of these feature options");
  }

  @Test
  public void aSecretsCredentialMovedToTheClientOptionsNamesIt() {
    int count = 0;
    for (String[] at : new String[][] {{"refresh", "refresh"}, {"clientid", "client.id"},
        {"clientsecret", "client.secret"}, {"scope", "client.scope"}}) {
      count += moved(feature("secrets", fhMap("exchange", fhMap(at[0], "c1"))),
          "feature.secrets.exchange." + at[0], at[1]);
    }
    Assumptions.assumeTrue(0 < count, "this SDK does not generate the secrets feature");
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

  // A feature that starts has the settings the model gives it, whether its
  // switch alone is given or the model starts it, and wherever this SDK sets
  // the switch.
  @Test
  public void aFeatureThatStartsHasTheModelsSettings() {
    Map<String, Object> features = Helpers.toMapAny(Config.makeConfig().get("feature"));
    List<List<String>> switches = new ArrayList<>(List.of(List.of()));
    features.keySet().forEach(name -> switches.add(List.of(name)));
    int held = 0;
    for (List<String> on : switches) {
      Map<String, Object> options = RunnerSupport.filled(turningOn(on));
      Map<String, Object> out = constructAt(options, Config.makeConfig());
      for (String name : features.keySet()) {
        Map<String, Object> own = Helpers.toMapAny(Helpers.toMapAny(features.get(name)).get("options"));
        if (null == own || !Boolean.TRUE.equals(RunnerSupport.walk(out, activePath(name)))) {
          continue;
        }
        for (String key : own.keySet()) {
          String path = RunnerSupport.pathOf("feature") + "." + name + "." + key;
          if (!"active".equals(key) && null == RunnerSupport.walk(options, path)) {
            assertEquals(own.get(key), RunnerSupport.walk(out, path), path);
            held++;
          }
        }
      }
    }
    System.out.println("features: a client held " + held + " setting(s) of the model");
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

  // The config omits the name where it is the default.
  static String nameOf(Map<String, Object> scheme) {
    Map<String, Object> auth = Helpers.toMapAny(scheme.get("auth"));
    return null != auth && auth.get("name") instanceof String name && !name.isEmpty() ? name : "Authorization";
  }

  // Each scheme a set sends alone, placing a credential, sends it from the
  // options its slots bind, as the scheme's kind writes it.
  @Test
  public void aCredentialIsSentThroughItsBinding() {
    List<String> kinds = new ArrayList<>();
    for (Map<String, Object> set : RunnerSupport.sets()) {
      List<Map<String, Object>> inset = Option.setSchemes(set);
      if (1 != inset.size() || !RunnerSupport.PLACING.contains(inset.get(0).get("kind"))) {
        continue;
      }
      Map<String, Object> s = inset.get(0);
      Map<String, Object> opts = RunnerSupport.schemeCredential(s, "k1", "s1");
      if (s.get("name") instanceof String name && !name.isEmpty()) {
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
    Assumptions.assumeTrue(!kinds.isEmpty(),
        "this SDK declares no scheme placing a credential that a set sends alone");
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

  // Whether the config itself sets a credential the first set reads.
  static boolean keylessConfigured(Map<String, Object> options) {
    for (String id : credentialIds()) {
      Object value = RunnerSupport.walk(options, RunnerSupport.homeOf(RunnerSupport.pathOf(id)));
      if (value instanceof String && !"".equals(value)) {
        return true;
      }
    }
    return false;
  }

  // The active feature that resolves the credential, in these options, or null.
  static String resolver(Map<String, Object> options) {
    for (String name : List.of("secrets", "station")) {
      if (Boolean.TRUE.equals(RunnerSupport.walk(options, RunnerSupport.pathOf("feature." + name + ".active")))) {
        return name;
      }
    }
    return null;
  }

  // A config that starts such a feature leaves the keyless tests nothing to prove.
  static void skipResolved() {
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(fhMap("base", KEYLESS_BASE,
        "auth", fhMap("active", false))));
    String name = resolver(client.options());
    Assumptions.assumeTrue(null == name, "keyless: skipped, the " + name + " feature resolves the credential");
  }

  static Map<String, Object> firstScheme(Map<String, Object> config) {
    Object list = config.get("schemes");
    return list instanceof List && !((List<Object>) list).isEmpty()
        ? Helpers.toMapAny(((List<Object>) list).get(0)) : null;
  }

  // The first set of schemes a client chooses between; none where the SDK
  // places no credential.
  static Map<String, Object> firstSet() {
    List<Map<String, Object>> sets = RunnerSupport.sets();
    return sets.isEmpty() ? null : sets.get(0);
  }

  // The options the first set reads, else the first scheme's.
  static List<String> credentialIds() {
    Map<String, Object> first = firstSet();
    return null != first ? RunnerSupport.setIds(first)
        : RunnerSupport.slotIds(firstScheme(Config.makeConfig()));
  }

  // A header name in lower case, and with its first letter upper case.
  static List<String> spellings(String name) {
    String lower = name.toLowerCase(Locale.ROOT);
    return List.of(lower, lower.substring(0, 1).toUpperCase(Locale.ROOT) + lower.substring(1));
  }

  // Each header of a request, by lower-cased name, a name spelled twice joined.
  static Map<String, String> lowered(Map<String, Object> fetchdef) {
    Map<String, String> out = new LinkedHashMap<>();
    if (fetchdef.get("headers") instanceof Map) {
      ((Map<String, Object>) fetchdef.get("headers")).forEach((name, value) -> out.merge(
          name.toLowerCase(Locale.ROOT), String.valueOf(value), (one, two) -> one + ", " + two));
    }
    return out;
  }

  static Map<String, Object> schemeAt(String where, String name) {
    return fhMap("auth", fhMap("in", where, "name", name));
  }

  // The options that set a value under a scheme's name for every call: a header
  // or a cookie, in each spelling of the header, or a parameter's default.
  static List<Map<String, Object>> ways(Map<String, Object> scheme, String value) {
    String name = nameOf(scheme);
    if ("query".equals(where(scheme))) {
      return List.of(fhMap("params", fhMap(name, value)));
    }
    boolean cookie = "cookie".equals(where(scheme));
    String text = cookie ? "theme=dark; " + name + "=" + value : value;
    return spellings(cookie ? "cookie" : name).stream()
        .map((header) -> fhMap("headers", fhMap(header, text))).toList();
  }

  // What the first set is refused without (`credential`) and the options that
  // set it (`option`), by path; with no set, the first scheme's, else the config's.
  static List<String> firstPaths(String key, String legacy) {
    Map<String, Object> first = firstSet();
    if (null != first) {
      List<String> out = new ArrayList<>();
      for (Object id : first.get(key) instanceof List ? (List<Object>) first.get(key) : List.of()) {
        out.add(Option.path(String.valueOf(id)));
      }
      return out;
    }
    Map<String, Object> config = Config.makeConfig();
    return keylessNames(firstScheme(config), config, legacy);
  }

  // Whether the first set, else the first scheme, signs.
  static boolean firstSigns() {
    Map<String, Object> first = firstSet();
    Map<String, Object> scheme = firstScheme(Config.makeConfig());
    List<Map<String, Object>> schemes = null != first ? Option.setSchemes(first)
        : null == scheme ? List.of() : List.of(scheme);
    for (Map<String, Object> each : schemes) {
      if ("hmac".equals(each.get("kind"))) {
        return true;
      }
    }
    return false;
  }

  // A client built with no credential, outside test mode, as this SDK's config
  // describes it: created, with its one request carrying none, unless the
  // project requires the credential, when construction is refused.
  @Test
  public void keyless() {
    Map<String, Object> config = Config.makeConfig();
    Map<String, Object> options = configured(config);
    List<String> required = firstPaths("credential", "credential");
    List<Map<String, Object>> placing = new ArrayList<>();
    if (null != firstSet()) {
      for (Map<String, Object> scheme : Option.setSchemes(firstSet())) {
        if (!"hmac".equals(scheme.get("kind"))) {
          placing.add(scheme);
        }
      }
    }
    else {
      placing.add(fhMap("auth", options.get("auth")));
    }
    Assumptions.assumeFalse(firstSigns(),
        "keyless: skipped, the first scheme signs, which the hmac feature does");
    skipResolved();
    Assumptions.assumeFalse(keylessConfigured(options),
        "keyless: skipped, this SDK's config sets a credential");

    List<String> urls = new ArrayList<>();
    List<Map<String, String>> sent = new ArrayList<>();
    Utility.FetcherFn fetcher = (ctx, fullurl, fetchdef) -> {
      urls.add(fullurl);
      sent.add(lowered(fetchdef));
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
    for (Map<String, Object> scheme : placing) {
      Map<String, Object> auth = Helpers.toMapAny(scheme.get("auth"));
      if (auth == null) {
        auth = new LinkedHashMap<>();
      }
      String name = auth.get("name") instanceof String ? (String) auth.get("name") : "";
      String where = auth.get("in") instanceof String ? (String) auth.get("in") : "";
      List<String> absent = new ArrayList<>(List.of("authorization", "cookie"));
      if (("".equals(where) || "header".equals(where)) && !"".equals(name)) {
        absent.add(name.toLowerCase(Locale.ROOT));
      }
      for (String header : absent) {
        assertFalse(headers.containsKey(header), header + " was sent: " + seen);
      }
      if ("query".equals(where) && !"".equals(name)) {
        String query = URI.create(urls.get(0)).getRawQuery();
        for (String pair : null == query ? new String[0] : query.split("&")) {
          String key = URLDecoder.decode(pair.split("=", 2)[0], StandardCharsets.UTF_8);
          assertFalse(name.equals(key), "the credential parameter was sent: " + seen);
        }
      }
    }
    Pattern prefixed = Pattern.compile("^(basic|bearer)\\b", Pattern.CASE_INSENSITIVE);
    for (String value : headers.values()) {
      assertFalse(prefixed.matcher(value).find(), "a credential header was sent: " + seen);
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
    // A project may start cache for every client, which would answer the repeats.
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(fhMap("base", KEYLESS_BASE,
        "auth", fhMap("active", false), "headers", fhMap("x-probe-a", "1"),
        "feature", fhMap("cache", fhMap("active", false)), "utility", fhMap("fetcher", fetcher))));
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

  // What an unauthorized answer says where the first set lacks these options, and
  // the feature that would place a credential for one of its schemes.
  static String unset(List<String> names) {
    int last = names.size() - 1;
    String listed = 0 < last
        ? String.join(", ", names.subList(0, last)) + " and " + names.get(last) : names.get(0);
    String said = ": the " + listed + (0 < last ? " options are" : " option is") + " not set";
    for (Map<String, Object> scheme : Option.setSchemes(firstSet())) {
      if (null != scheme.get("feature")
          && idPaths(RunnerSupport.slotIds(scheme)).stream().anyMatch(names::contains)) {
        return said + (0 < last ? ", and" : " and") + " the " + scheme.get("feature") + " feature is not active";
      }
    }
    return said;
  }

  // The keyless client's request answered 401, through the steps an operation
  // takes from its point to its response: the error names the options the
  // scheme takes that the client has not set, and only those. With auth
  // switched off it says that, and with a credential it reads as it always has.
  @Test
  public void keyless401() {
    Map<String, Object> config = Config.makeConfig();
    Map<String, Object> options = configured(config);
    List<String> required = firstPaths("credential", "credential");
    List<String> needs = firstPaths("option", "needs");
    Assumptions.assumeFalse(firstSigns(),
        "keyless: skipped, the first scheme signs, which the hmac feature does");
    skipResolved();
    Assumptions.assumeFalse(keylessConfigured(options),
        "keyless: skipped, this SDK's config sets a credential");

    Function<Map<String, Object>, String> answer = (set) -> answer401(set, null, fhMap()).message();

    String bare = "request: 401: Unauthorized";
    String named = String.join(" and ", needs);
    if (required.isEmpty()) {
      assertEquals(needs.isEmpty() ? bare : bare + unset(needs), answer.apply(fhMap()));
      System.out.println("keyless: 401 names " + (needs.isEmpty() ? "no option" : named));
      if (1 < needs.size()) {
        List<String> set = needs.subList(1, needs.size());
        Map<String, Object> only = new LinkedHashMap<>();
        for (String name : set) {
          RunnerSupport.place(only, RunnerSupport.homeOf(name), "k1");
        }
        assertEquals(bare + unset(needs.subList(0, 1)), answer.apply(only));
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

    // What the caller sets under the scheme's name goes out where the client
    // places no credential and gives way to the one it places, once either way,
    // and the refusal names no option. A set of several schemes has no one name.
    List<Map<String, Object>> first = Option.setSchemes(firstSet());
    Map<String, Object> scheme = first.isEmpty() ? fhMap("auth", options.get("auth")) : first.get(0);
    if (1 < first.size() || (null == RunnerSupport.walk(scheme, "auth.name") && needs.isEmpty())) {
      System.out.println("keyless: 401 with the caller's own credential: none, the first set has no one name");
      return;
    }
    int sent = 0;
    int replaced = 0;
    int read = 0;
    for (Map<String, Object> way : ways(scheme, "OWN01")) {
      for (Map<String, Object> set : List.of(fhMap(), authOff(), keys)) {
        Refusal got = answer401(merged(set, way), scheme, fhMap());
        String value = carried(got.wire(), scheme);
        if (keys == set) {
          assertTrue(null != value && !value.contains("OWN01") && !value.contains(", "),
              way + " with " + set + ": " + got.wire());
          replaced++;
        }
        else {
          assertEquals("OWN01", value, way + " with " + set + ": " + got.wire());
          sent++;
        }
        assertEquals(bare, got.message(), way + " with " + set);
        read++;
      }
    }
    System.out.println("keyless: 401 with the caller's own " + where(scheme) + ": sent " + sent
        + ", replaced " + replaced + ", bare " + read);
  }

  // The options a client of this SDK's own config makes, where the generator
  // sets each. A base of its own leaves the set to the caller and the values.
  static Map<String, Object> chose(Map<String, Object> options) {
    ProjectNameSDK client = ProjectNameSDK.testSDK(null, null);
    Utility utility = client.getUtility();
    Map<String, Object> given = RunnerSupport.atPath(merged(fhMap("base", KEYLESS_BASE), options));
    Context ctx = utility.makeContext.apply(fhMap("options", given, "config", Config.makeConfig()), null);
    ctx.client = client;
    ctx.utility = utility;
    return RunnerSupport.atHome(utility.makeOptions.apply(ctx));
  }

  static Object chosen(Map<String, Object> options) {
    return RunnerSupport.walk(chose(options), "auth.scheme");
  }

  static void refusedBy(Map<String, Object> options, String code, String... words) {
    refusedAs(() -> chose(options), options, code, words);
  }

  // Options holding a value at each of these paths.
  static Map<String, Object> holding(List<String> paths, String value) {
    Map<String, Object> opts = new LinkedHashMap<>();
    for (String path : paths) {
      RunnerSupport.place(opts, path, value);
    }
    return opts;
  }

  static List<String> idPaths(List<String> ids) {
    List<String> out = new ArrayList<>();
    for (String id : ids) {
      out.add(Option.path(id));
    }
    return out;
  }

  static boolean setSigns(Map<String, Object> set) {
    for (Map<String, Object> scheme : Option.setSchemes(set)) {
      if ("hmac".equals(scheme.get("kind"))) {
        return true;
      }
    }
    return false;
  }

  static boolean generated(String name) {
    Map<String, Object> feature = Helpers.toMapAny(Config.makeConfig().get("feature"));
    return null != feature && feature.containsKey(name);
  }

  static List<String> setList(Map<String, Object> set, String key) {
    List<String> out = new ArrayList<>();
    for (Object item : set.get(key) instanceof List ? (List<Object>) set.get(key) : List.of()) {
      out.add(String.valueOf(item));
    }
    return out;
  }

  // A value for each option a set's schemes read, and the signer on where the
  // set signs and this SDK carries it.
  static Map<String, Object> keysOf(Map<String, Object> set) {
    Map<String, Object> keys = holding(idPaths(RunnerSupport.setIds(set)), "v1");
    if (setSigns(set) && generated("hmac")) {
      RunnerSupport.place(keys, RunnerSupport.pathOf("feature.hmac.active"), true);
    }
    return keys;
  }

  // The options with the secrets and station features off, where this SDK carries
  // them: a model that switches one on exempts every client from the refusal.
  static Map<String, Object> quietly(Map<String, Object> options) {
    for (String name : List.of("secrets", "station")) {
      if (generated(name)) {
        RunnerSupport.place(options, RunnerSupport.pathOf("feature." + name + ".active"), false);
      }
    }
    return options;
  }

  // The options naming a set.
  static Map<String, Object> naming(Map<String, Object> options, Object name) {
    RunnerSupport.place(options, "auth.scheme", name);
    return options;
  }

  // Whether a client of a set can be built outside test mode.
  static boolean buildable(Map<String, Object> set) {
    return !setSigns(set) || generated("hmac") || setList(set, "credential").isEmpty();
  }

  static boolean holds(Map<String, Object> set, Object name) {
    for (Map<String, Object> scheme : Option.setSchemes(set)) {
      if (Objects.equals(name, scheme.get("name"))) {
        return true;
      }
    }
    return false;
  }

  record Refusal(ProjectNameSDK client, Map<String, Object> wire, String message) {}

  // A request the server refuses as unauthorized, for a client of these options:
  // what it sent, and the message. Its operation declares the scheme's name as an
  // argument, which the match gives or not.
  static Refusal answer401(Map<String, Object> options, Map<String, Object> scheme,
      Map<String, Object> match) {
    return refusedCall(options, scheme, fhMap("reqmatch", match));
  }

  static Refusal refusedCall(Map<String, Object> options, Map<String, Object> scheme,
      Map<String, Object> call) {
    Map<String, Object> wire = new LinkedHashMap<>();
    Utility.FetcherFn fetcher = (ctx, fullurl, fetchdef) -> {
      wire.putAll(fhMap("url", fullurl, "headers", lowered(fetchdef)));
      Map<String, Object> res = new LinkedHashMap<>();
      res.put("status", 401);
      res.put("statusText", "Unauthorized");
      res.put("headers", fhMap("content-type", "application/json"));
      res.put("json", (Supplier<Object>) LinkedHashMap::new);
      return res;
    };
    Map<String, Object> opts = merged(fhMap("base", KEYLESS_BASE, "utility", fhMap("fetcher", fetcher)),
        options);
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(opts));
    Utility utility = client.getUtility();
    Map<String, Object> args = fhMap("params", new ArrayList<>());
    if (null != scheme) {
      args.put(where(scheme), List.of(
          fhMap("name", nameOf(scheme), "orig", nameOf(scheme), "kind", where(scheme))));
    }
    Map<String, Object> point = fhMap("parts", new ArrayList<>(), "args", args,
        "params", new ArrayList<>(), "alias", fhMap(), "transform", fhMap());
    Context ctx = utility.makeContext.apply(
        merged(fhMap("opname", "list", "point", point), call), client.getRootCtx());
    utility.makeSpec.apply(ctx);
    utility.makeRequest.apply(ctx);
    utility.makeResponse.apply(ctx);
    assertTrue(ctx.result.err instanceof SdkError, options + ": " + ctx.result.err);
    assertEquals("request_status", ((SdkError) ctx.result.err).code, ctx.result.err.getMessage());
    assertEquals(401, ctx.result.status, String.valueOf(options));
    return new Refusal(client, wire, ctx.result.err.getMessage());
  }

  // A set is named by its schemes' declared names joined by +, in any order; a
  // set of one scheme by that name, or by a kind no other scheme has. A name no
  // set sends alone, an unknown name and a shared kind are refused, listing the sets.
  @Test
  public void authSchemeNamesASet() {
    List<Map<String, Object>> sets = RunnerSupport.sets();
    List<Map<String, Object>> named = new ArrayList<>();
    for (Map<String, Object> set : sets) {
      if (!"".equals(set.get("name")) && buildable(set)) {
        named.add(set);
      }
    }
    Assumptions.assumeTrue(!named.isEmpty(), "this SDK declares no named set");
    List<Map<String, Object>> schemes = new ArrayList<>();
    List<Object> kinds = new ArrayList<>();
    List<Object> names = new ArrayList<>();
    for (Map<String, Object> set : sets) {
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        if (!names.contains(scheme.get("name"))) {
          schemes.add(scheme);
          names.add(scheme.get("name"));
          kinds.add(scheme.get("kind"));
        }
      }
    }
    int bykind = 0;
    for (Map<String, Object> set : named) {
      List<String> inset = new ArrayList<>();
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        inset.add(String.valueOf(scheme.get("name")));
      }
      List<String> reversed = new ArrayList<>(inset);
      Collections.reverse(reversed);
      for (Object name : List.of(set.get("name"), String.join("+", reversed))) {
        assertEquals(set.get("name"), chosen(naming(keysOf(set), name)), String.valueOf(name));
      }
      Object kind = Option.setSchemes(set).get(0).get("kind");
      if (1 == inset.size() && 1 == Collections.frequency(kinds, kind) && !names.contains(kind)) {
        assertEquals(set.get("name"), chosen(naming(keysOf(set), kind)), String.valueOf(kind));
        bykind++;
      }
    }
    List<String> all = new ArrayList<>();
    for (Map<String, Object> set : sets) {
      all.add(String.valueOf(set.get("name")));
    }
    refusedBy(naming(new LinkedHashMap<>(), "zznoset"), "scheme_unknown", "'zznoset'", String.join(", ", all));
    int refusals = 1;
    List<Object> alone = new ArrayList<>();
    for (Map<String, Object> set : sets) {
      List<Map<String, Object>> inset = Option.setSchemes(set);
      if (1 == inset.size()) {
        alone.add(inset.get(0).get("name"));
      }
    }
    for (Map<String, Object> inner : schemes) {
      if (alone.contains(inner.get("name"))) {
        continue;
      }
      String holder = "";
      for (Map<String, Object> set : sets) {
        if (holds(set, inner.get("name"))) {
          holder = String.valueOf(set.get("name"));
          break;
        }
      }
      refusedBy(naming(new LinkedHashMap<>(), inner.get("name")), "scheme_unknown",
          "'" + inner.get("name") + "'", holder);
      refusals++;
      break;
    }
    for (Object kind : kinds) {
      if (1 < Collections.frequency(kinds, kind) && !names.contains(kind)) {
        refusedBy(naming(new LinkedHashMap<>(), kind), "scheme_ambiguous", "'" + kind + "'");
        refusals++;
        break;
      }
    }
    System.out.println("sets: named " + named.size() + " set(s), " + bykind + " by kind, refused "
        + refusals + " name(s)");
  }

  // With none named, the server in use names the set; else the first set whose
  // every option has a value; else the first, sent with what it has.
  @Test
  public void withNoSetNamedTheFirstWhoseEveryOptionHasAValue() {
    List<Map<String, Object>> sets = RunnerSupport.sets();
    List<Map<String, Object>> usable = new ArrayList<>();
    for (Map<String, Object> set : sets) {
      if (buildable(set)) {
        usable.add(set);
      }
    }
    Assumptions.assumeTrue(2 <= sets.size() && 2 <= usable.size(), "this SDK declares one set");
    int met = 0;
    for (Map<String, Object> set : usable) {
      List<String> given = RunnerSupport.setIds(set);
      Map<String, Object> expected = null;
      for (Map<String, Object> s : sets) {
        if (given.containsAll(RunnerSupport.setIds(s))) {
          expected = s;
          break;
        }
      }
      Object expectedName = null == expected ? null : expected.get("name");
      assertEquals(expectedName, chosen(keysOf(set)), String.valueOf(set.get("name")));
      if (Objects.equals(expectedName, set.get("name"))) {
        met++;
      }
    }
    assertEquals(sets.get(0).get("name"), chosen(fhMap("test", fhMap("active", true))),
        "with nothing set");
    int byserver = 0;
    Object servers = Config.makeConfig().get("servers");
    for (Object one : servers instanceof List ? (List<Object>) servers : List.of()) {
      Map<String, Object> server = Helpers.toMapAny(one);
      if (null == server || !server.containsKey("set")) {
        continue;
      }
      Map<String, Object> set = null;
      for (Map<String, Object> s : sets) {
        if (Objects.equals(server.get("set"), s.get("name"))) {
          set = s;
        }
      }
      if (null == set || !buildable(set)) {
        continue;
      }
      Map<String, Object> opts = keysOf(set);
      RunnerSupport.place(opts, "server.name", server.get("name"));
      assertEquals(set.get("name"), chosen(opts), "server " + server.get("name"));
      byserver++;
    }
    System.out.println("sets: chose " + met + " of " + usable.size() + " set(s) by their values, "
        + byserver + " by the server");
  }

  // Where the project requires its credential, a client no set of which it can
  // send is refused, naming every set that needs one, sets by or and options by
  // and; a set the caller names is refused without its own options, by path.
  @Test
  public void refusesAClientThatCanSendNoSetNamingEach() {
    List<Map<String, Object>> sets = RunnerSupport.sets();
    List<Map<String, Object>> required = new ArrayList<>();
    for (Map<String, Object> set : sets) {
      if (!setList(set, "credential").isEmpty()) {
        required.add(set);
      }
    }
    Assumptions.assumeTrue(!required.isEmpty() && !setList(sets.get(0), "credential").isEmpty(),
        "this SDK's project requires no credential of its first set");
    String words = "set the " + String.join(" and ", idPaths(setList(sets.get(0), "credential"))) + " option";
    if (1 < required.size()) {
      List<String> each = new ArrayList<>();
      for (Map<String, Object> set : required) {
        List<String> quoted = new ArrayList<>();
        for (String path : idPaths(setList(set, "credential"))) {
          quoted.add("`" + path + "`");
        }
        each.add(String.join(" and ", quoted));
      }
      words = "set " + String.join(", or ", each);
    }
    refusedBy(quietly(new LinkedHashMap<>()), "auth_required", words,
        "set " + RunnerSupport.pathOf("auth.active") + " to false");
    int named = 0;
    for (Map<String, Object> set : required) {
      if ("".equals(set.get("name")) || !buildable(set)) {
        continue;
      }
      refusedBy(naming(quietly(new LinkedHashMap<>()), set.get("name")), "auth_required",
          "set the " + String.join(" and ", idPaths(setList(set, "credential"))) + " option");
      chosen(naming(quietly(keysOf(set)), set.get("name")));
      named++;
    }
    System.out.println("sets: refused naming " + required.size() + " set(s), and " + named
        + " named set(s) without their own options");
  }

  // auth.name and auth.prefix place the credential of a set of one scheme; a
  // set of several places each where the API declares it, and refuses either.
  @Test
  public void aSetOfSeveralSchemesTakesNoAuthNameOrPrefix() {
    List<Map<String, Object>> several = new ArrayList<>();
    for (Map<String, Object> set : RunnerSupport.sets()) {
      if (1 < Option.setSchemes(set).size() && buildable(set)) {
        several.add(set);
      }
    }
    Assumptions.assumeTrue(!several.isEmpty(), "every set of this SDK holds one scheme");
    for (Map<String, Object> set : several) {
      for (String key : List.of("name", "prefix")) {
        Map<String, Object> opts = naming(keysOf(set), set.get("name"));
        RunnerSupport.place(opts, "auth." + key, "zz");
        refusedBy(opts, "set_placement", "'" + set.get("name") + "'", RunnerSupport.pathOf("auth." + key));
      }
    }
    System.out.println("sets: refused auth.name and auth.prefix for " + several.size()
        + " set(s) of several schemes");
  }

  // What one request of a client of these options carried.
  static Map<String, Object> sentWith(Map<String, Object> options) {
    List<Map<String, Object>> seen = new ArrayList<>();
    Utility.FetcherFn fetcher = (ctx, fullurl, fetchdef) -> {
      seen.add(fhMap("url", fullurl, "headers", lowered(fetchdef)));
      Map<String, Object> res = new LinkedHashMap<>();
      res.put("status", 200);
      res.put("ok", true);
      res.put("json", (Supplier<Object>) LinkedHashMap::new);
      return res;
    };
    Map<String, Object> res = new ProjectNameSDK(RunnerSupport.atPath(merged(options,
        fhMap("base", KEYLESS_BASE, "utility", fhMap("fetcher", fetcher)))))
        .direct(fhMap("path", "/probe", "method", "GET"));
    assertTrue(Boolean.TRUE.equals(res.get("ok")) && !seen.isEmpty(), "the request failed: " + res.get("err"));
    return seen.get(0);
  }

  // What one request carries under a scheme, where that scheme places it.
  static String carried(Map<String, Object> wire, Map<String, Object> scheme) {
    String name = nameOf(scheme);
    Map<String, String> headers = (Map<String, String>) wire.get("headers");
    List<String> found = new ArrayList<>();
    if ("query".equals(where(scheme))) {
      String query = URI.create(String.valueOf(wire.get("url"))).getRawQuery();
      for (String pair : null == query ? new String[0] : query.split("&")) {
        String[] kv = pair.split("=", 2);
        if (name.equals(URLDecoder.decode(kv[0], StandardCharsets.UTF_8))) {
          found.add(2 == kv.length ? URLDecoder.decode(kv[1], StandardCharsets.UTF_8) : "");
        }
      }
    }
    else if ("cookie".equals(where(scheme))) {
      for (String piece : headers.getOrDefault("cookie", "").split(";")) {
        String[] kv = piece.trim().split("=", 2);
        if (name.equals(kv[0])) {
          found.add(2 == kv.length ? kv[1] : "");
        }
      }
    }
    else if (headers.containsKey(name.toLowerCase(Locale.ROOT))) {
      found.add(headers.get(name.toLowerCase(Locale.ROOT)));
    }
    return found.isEmpty() ? null : String.join(", ", found);
  }

  static String formed(Map<String, Object> scheme, String value) {
    Map<String, Object> auth = Helpers.toMapAny(scheme.get("auth"));
    String prefix = "header".equals(where(scheme)) && null != auth && auth.get("prefix") instanceof String p
        ? p : "";
    return prefix.isEmpty() ? value : prefix + " " + value;
  }

  // Whether both schemes send under one name in one place.
  static boolean alike(Map<String, Object> one, Map<String, Object> two) {
    return where(one).equals(where(two)) && ("header".equals(where(one))
        ? nameOf(one).equalsIgnoreCase(nameOf(two)) : nameOf(one).equals(nameOf(two)));
  }

  // The schemes of a set whose credential goes out: of those alike, the last.
  static List<Map<String, Object>> sending(List<Map<String, Object>> schemes) {
    return schemes.stream().filter((x) -> schemes.stream().skip(1 + schemes.indexOf(x))
        .noneMatch((y) -> alike(x, y))).toList();
  }

  // The schemes of a set that no other scheme of it is alike to.
  static List<Map<String, Object>> unshared(List<Map<String, Object>> schemes) {
    return schemes.stream().filter((x) -> schemes.stream().noneMatch((y) -> x != y && alike(x, y))).toList();
  }

  // With no feature placing it, each scheme of a set of several sends its own
  // options where the API declares it, whether the set is named or chosen by
  // its values. Of schemes that share a place the last one's credential is there.
  @Test
  public void aSetOfSeveralSchemesPlacesEachCredentialWhereItsSchemeDeclaresIt() {
    List<Map<String, Object>> several = new ArrayList<>();
    for (Map<String, Object> set : RunnerSupport.sets()) {
      List<Map<String, Object>> schemes = Option.setSchemes(set);
      if (1 < schemes.size() && schemes.stream().allMatch((s) -> RunnerSupport.PLACING.contains(s.get("kind")))) {
        several.add(set);
      }
    }
    Assumptions.assumeTrue(!several.isEmpty(),
        "this SDK declares no set of several schemes that each place a credential");
    int count = 0;
    for (Map<String, Object> set : several) {
      List<Map<String, Object>> schemes = Option.setSchemes(set);
      List<String[]> own = new ArrayList<>();
      Map<String, Object> keys = new LinkedHashMap<>();
      for (int i = 0; i < schemes.size(); i++) {
        own.add(new String[] {"ZZSET" + i + "A", "ZZSET" + i + "B"});
        keys.putAll(RunnerSupport.schemeCredential(schemes.get(i), own.get(i)[0],
            "basic".equals(schemes.get(i).get("kind")) ? own.get(i)[1] : null));
      }
      List<Map<String, Object>> ways = new ArrayList<>();
      ways.add(merged(keys, fhMap("auth", fhMap("scheme", set.get("name")))));
      if (Objects.equals(set.get("name"), chosen(keys))) {
        ways.add(keys);
      }
      for (Map<String, Object> options : ways) {
        Map<String, Object> wire = sentWith(quietly(options));
        for (Map<String, Object> scheme : sending(schemes)) {
          String[] pair = own.get(schemes.indexOf(scheme));
          String value = "basic".equals(scheme.get("kind"))
              ? Base64.getEncoder().encodeToString((pair[0] + ":" + pair[1]).getBytes(StandardCharsets.UTF_8))
              : pair[0];
          assertEquals(formed(scheme, value), carried(wire, scheme),
              set.get("name") + ": " + scheme.get("name") + ": " + wire);
          count++;
        }
      }
    }
    System.out.println("sets: placed " + count + " credential(s) of " + several.size()
        + " set(s) of several schemes, each where its scheme declares it");
  }

  record Sent(ProjectNameSDK client, Map<String, Object> wire) {}

  // What one direct call of a client of these options sent.
  static Sent directly(Map<String, Object> options, Map<String, Object> args) {
    List<Map<String, Object>> seen = new ArrayList<>();
    Utility.FetcherFn fetcher = (ctx, fullurl, fetchdef) -> {
      seen.add(fhMap("url", fullurl, "headers", lowered(fetchdef)));
      Map<String, Object> res = new LinkedHashMap<>();
      res.put("status", 200);
      res.put("ok", true);
      res.put("json", (Supplier<Object>) LinkedHashMap::new);
      return res;
    };
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(merged(options,
        fhMap("base", KEYLESS_BASE, "utility", fhMap("fetcher", fetcher)))));
    Map<String, Object> res = client.direct(merged(fhMap("path", "/probe", "method", "GET"), args));
    assertTrue(Boolean.TRUE.equals(res.get("ok")) && 1 == seen.size(),
        "the request failed: " + res.get("err") + ", " + seen.size() + " sent");
    return new Sent(client, seen.get(0));
  }

  // The schemes of a set that place a credential, where a signer signs.
  static List<Map<String, Object>> placers(Map<String, Object> set) {
    return Option.setSchemes(set).stream().filter((s) -> !"hmac".equals(s.get("kind"))).toList();
  }

  // A value that went out as a credential is one the cleaned copies mask.
  static boolean registered(ProjectNameSDK client, String value) {
    Object cleaned = client.getUtility().clean.apply(client.getRootCtx(), fhMap("probe", value));
    return !String.valueOf(cleaned).contains(value);
  }

  // A key for the first set, which may need no option.
  static Map<String, Object> firstKeys(String value) {
    List<String> needs = firstPaths("option", "needs");
    return needs.isEmpty() ? RunnerSupport.credential(value) : holding(needs, value);
  }

  // auth.name moves the credential of a set of one scheme. What the caller sets
  // under either name goes out where the client places none, and is a value to
  // clean; both names give way to a credential the client places.
  @Test
  public void whatACallerSetsUnderARenamedCredential() {
    List<Map<String, Object>> declared = placers(firstSet());
    Assumptions.assumeTrue(1 == declared.size() && 1 == Option.setSchemes(firstSet()).size()
        && !keylessConfigured(configured(Config.makeConfig())),
        "the first set of this SDK places no one credential a client could rename");
    skipResolved();
    String renamed = "X-App-Id";
    List<Map<String, Object>> without = new ArrayList<>();
    without.add(fhMap("auth", fhMap("name", renamed, "active", false)));
    if (firstPaths("credential", "credential").isEmpty()) {
      without.add(fhMap("auth", fhMap("name", renamed)));
    }
    String where = where(declared.get(0));
    Map<String, Object> moved = schemeAt(where, renamed);
    int sent = 0;
    int replaced = 0;
    for (Map<String, Object> scheme : List.of(declared.get(0), moved)) {
      for (Map<String, Object> way : ways(scheme, "RENAMED01")) {
        for (Map<String, Object> options : without) {
          Refusal got = answer401(merged(options, way), scheme, fhMap());
          assertEquals("RENAMED01", carried(got.wire(), scheme), way + " with " + options + ": " + got.wire());
          assertTrue(registered(got.client(), "RENAMED01"), way + " went out unregistered");
          sent++;
        }
        Map<String, Object> options = merged(firstKeys("KEYED01"), way);
        RunnerSupport.place(options, "auth.name", renamed);
        Map<String, Object> wire = answer401(options, scheme, fhMap()).wire();
        String value = carried(wire, moved);
        assertFalse(wire.toString().contains("RENAMED01") || null == value || value.contains(", "),
            way + " went out beside the credential: " + wire);
        replaced++;
      }
    }
    System.out.println("renamed: the caller's " + where + " went out " + sent + " time(s) and gave way "
        + replaced + " time(s)");
  }

  // A client's header replaces the default of the same name, so one goes out.
  @Test
  public void aClientsHeaderReplacesADefaultWhateverItsCase() {
    Map<String, Object> defaults = Helpers.toMapAny(configured(Config.makeConfig()).get("headers"));
    Assumptions.assumeTrue(null != defaults && !defaults.isEmpty(), "this SDK sends no header by default");
    for (String name : defaults.keySet()) {
      for (String own : spellings(name)) {
        Map<String, Object> wire = directly(
            merged(authOff(), fhMap("headers", fhMap(own, "CLIENT01"))), fhMap()).wire();
        assertEquals("CLIENT01", carried(wire, schemeAt("header", name)), own + ": " + wire);
      }
    }
  }

  // What a call passes under a name, itself or as its operation's argument, goes
  // out in place of the client's and of the credential, and the call is not
  // changed. A query argument gives way to the credential, and is then no secret.
  @Test
  public void whatACallPassesReplacesTheClientsWhateverAHeadersCase() {
    List<Map.Entry<Map<String, Object>, Map<String, Object>>> cases =
        new ArrayList<>(List.of(Map.entry(schemeAt("header", "x-probe-a"), authOff())));
    List<Map<String, Object>> first = placers(firstSet());
    if (!first.isEmpty()) {
      cases.add(Map.entry(first.get(0), authOff()));
      if (1 == Option.setSchemes(firstSet()).size()) {
        cases.add(Map.entry(first.get(0), firstKeys("KEYED01")));
      }
    }
    int sent = 0;
    for (int i = 0; i < cases.size(); i++) {
      Map<String, Object> scheme = cases.get(i).getKey();
      String name = nameOf(scheme);
      List<Map<String, Object>> calls = new ArrayList<>(ways(scheme, "CALL01"));
      Collections.reverse(calls);
      if ("query".equals(where(scheme))) {
        calls = List.of(fhMap("query", fhMap(name, "CALL01")), fhMap("path", "/probe?" + name + "=CALL01"));
      }
      List<Map<String, Object>> clients = ways(scheme, "CLIENT01");
      for (int j = 0; j < calls.size(); j++) {
        String passed = calls.get(j).toString();
        Map<String, Object> options = merged(cases.get(i).getValue(), clients.get(j % clients.size()));
        Sent got = directly(options, calls.get(j));
        assertEquals("CALL01", carried(got.wire(), scheme), passed + " with " + options + ": " + got.wire());
        assertEquals(passed, calls.get(j).toString(), "the call was changed");
        assertTrue(0 == i || registered(got.client(), "CALL01"), passed + " went out unregistered");
        Refusal argued = answer401(options, scheme, fhMap(name, "CALL01"));
        boolean yields = "query".equals(where(scheme)) && 2 == i;
        assertEquals(yields ? "KEYED01" : "CALL01", carried(argued.wire(), scheme),
            "an argument with " + options + ": " + argued.wire());
        assertFalse(yields && registered(argued.client(), "CALL01"), "what gave way was registered");
        // Through a binary handle, what the entity's match holds is the call's own.
        Refusal filed = refusedCall(options, scheme, fhMap("match", fhMap(name, "HELD01"),
            "ctrl", fhMap("transfer", fhMap("slot", "", "direction", "write"))));
        assertEquals(yields ? "KEYED01" : "HELD01", carried(filed.wire(), scheme),
            "a handle with " + options + ": " + filed.wire());
        sent += yields ? 1 : 2;
      }
    }
    System.out.println("call: what a call passed went out " + sent + " time(s)");
  }

  // In a set of several, what the caller sets stands in for the one scheme it names
  // and goes out beside the credentials of the others. Under the first set's
  // name it gives way to another set, and goes out where that one sends nothing.
  @Test
  public void whatACallerSetsBesideASet() {
    List<Map<String, Object>> first = placers(firstSet());
    List<Map<String, Object>> several = new ArrayList<>();
    List<Map<String, Object>> others = new ArrayList<>();
    List<Map<String, Object>> sets = RunnerSupport.sets();
    for (Map<String, Object> set : sets) {
      List<Map<String, Object>> schemes = Option.setSchemes(set);
      if (!setList(set, "credential").isEmpty()
          || !schemes.stream().allMatch((s) -> RunnerSupport.PLACING.contains(s.get("kind")))) {
        continue;
      }
      if (1 < schemes.size() && !unshared(schemes).isEmpty()) {
        several.add(set);
      }
      if (set != sets.get(0) && !first.isEmpty() && schemes.stream().noneMatch(
          (s) -> first.stream().anyMatch((one) -> alike(one, s)))) {
        others.add(set);
      }
    }
    Assumptions.assumeTrue(!several.isEmpty() || !others.isEmpty(),
        "no set of this SDK leaves a name for the caller to set");
    skipResolved();

    int beside = 0;
    for (Map<String, Object> set : several) {
      for (Map<String, Object> scheme : unshared(Option.setSchemes(set))) {
        List<Map<String, Object>> rest = new ArrayList<>(Option.setSchemes(set));
        rest.remove(scheme);
        Map<String, Object> keys = new LinkedHashMap<>();
        for (Map<String, Object> other : rest) {
          keys.putAll(RunnerSupport.schemeCredential(other, "SETKEY01"));
        }
        for (Map<String, Object> way : ways(scheme, "CALLER01")) {
          Refusal got = answer401(naming(merged(keys, way), set.get("name")), scheme, fhMap());
          assertEquals("CALLER01", carried(got.wire(), scheme), set.get("name") + ": " + got.wire());
          for (Map<String, Object> other : rest) {
            String value = carried(got.wire(), other);
            assertTrue(null != value && !value.contains(", "),
                set.get("name") + ": " + other.get("name") + " beside " + way + ": " + got.wire());
          }
          assertEquals("request: 401: Unauthorized", got.message(), set.get("name") + ": " + way);
          beside++;
        }
      }
    }
    int dropped = 0;
    int kept = 0;
    for (Map<String, Object> set : others) {
      for (Map<String, Object> scheme : first) {
        for (Map<String, Object> way : ways(scheme, "CALLER01")) {
          Refusal got = answer401(naming(merged(keysOf(set), way), set.get("name")), scheme, fhMap());
          assertNull(carried(got.wire(), scheme), set.get("name") + ": beside the set: " + got.wire());
          dropped++;
          got = answer401(naming(merged(way), set.get("name")), scheme, fhMap());
          assertEquals("CALLER01", carried(got.wire(), scheme), set.get("name") + ": " + got.wire());
          kept++;
        }
      }
    }
    System.out.println("sets: the caller's credential went out beside " + beside
        + " credential(s), gave way to " + dropped + " other set(s), and went out for " + kept
        + " that sent none");
  }

  // A set whose scheme needs a feature that is off, the signer or the secrets
  // feature that refreshes a token the caller does not hold, constructs where the
  // project does not require its credential, and an unauthorized answer names it.
  // What the caller sets under the scheme's name goes out in its place.
  @Test
  public void a401NamesTheFeatureASetNeedsThatIsOff() {
    List<Map<String, Object>> needing = new ArrayList<>();
    for (Map<String, Object> set : RunnerSupport.sets()) {
      boolean needs = false;
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        needs = needs || null != scheme.get("feature");
      }
      if (needs && !"".equals(set.get("name"))) {
        needing.add(set);
      }
    }
    Assumptions.assumeTrue(!needing.isEmpty(), "no set of this SDK needs a feature");
    int named = 0;
    int refused = 0;
    int stood = 0;
    for (Map<String, Object> set : needing) {
      boolean signs = setSigns(set);
      Map<String, Object> options = signs
          ? holding(idPaths(RunnerSupport.setIds(set)), "v1") : new LinkedHashMap<>();
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        if (scheme.get("feature") instanceof String feature && generated(feature)) {
          RunnerSupport.place(options, RunnerSupport.pathOf("feature." + feature + ".active"), false);
        }
      }
      naming(options, set.get("name"));
      if (!setList(set, "credential").isEmpty()) {
        refusedBy(options, signs ? "hmac_inactive" : "auth_required");
        refused++;
        continue;
      }
      String said = answer401(options, null, fhMap()).message();
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        if (scheme.get("feature") instanceof String feature) {
          assertTrue(said.contains("the " + feature + " feature is not active"),
              set.get("name") + ": the refusal should name the " + feature + " feature: " + said);
        }
      }
      named++;
      List<Map<String, Object>> schemes = Option.setSchemes(set);
      Object header = RunnerSupport.walk(schemes.get(0), "hmac.header");
      if (1 != schemes.size() || (signs && null == header)) {
        continue;
      }
      Map<String, Object> scheme = signs ? schemeAt("header", String.valueOf(header)) : schemes.get(0);
      for (Map<String, Object> way : ways(scheme, "CALLER01")) {
        Refusal got = answer401(merged(options, way), scheme, fhMap());
        assertEquals("request: 401: Unauthorized", got.message(), set.get("name") + ": " + way);
        assertEquals("CALLER01", carried(got.wire(), scheme), set.get("name") + ": " + got.wire());
        stood++;
      }
    }
    System.out.println("features: " + named + " set(s) constructed with a feature off and a 401 named it, "
        + refused + " refused, the caller's credential sent for one on " + stood + " request(s)");
  }
}
