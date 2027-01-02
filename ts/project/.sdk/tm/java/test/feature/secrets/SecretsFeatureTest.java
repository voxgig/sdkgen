// Behavioural tests for the secrets feature (vendored @voxgig/sekreto) -
// the java port of tm/ts/test/feature/secrets/Secrets.test.ts and
// tm/go/test/feature/secrets/secrets_feature_test.go.
//
// The contract under test: the scheme's credential OPTION keeps its exact old
// meaning and always wins, because SecretsFeature places it FIRST in the provider
// chain (a provider named `options`) - explicit-beats-lookup falls
// out of sekreto's first-hit rule rather than from special-case logic.
// With the feature inactive nothing changes at all. With it active and the
// option unset, the chain (memory, env, dotenv, a custom provider, a
// vault) supplies the credential instead.
//
// This file lives in the test `feature/` container on purpose: `target
// add` trims it, along with the feature source and the vendored library,
// for a project whose model does not select `secrets`.
//
// WHY A LIVE CLIENT, NEVER FeatureHarness. FeatureHarness builds its
// utility from client.getUtility(), which is Utility.copy() - a SNAPSHOT
// of the function fields. A harness-based suite would therefore wrap a
// fetcher the real client never consults, and every "nothing reached the
// wire" assertion would hold vacuously, on a healthy SDK carrying no
// secrets feature at all. An assertion that cannot fail pins no rule. So
// every case here builds a LIVE client with a recording `system.fetch` and
// counts what actually crossed the transport, and every fail-closed case
// carries a CONTROL leg - the same construction with a WORKING provider,
// which must reach that same transport exactly once - so that a zero means
// REFUSED rather than UNWIRED.
//
// The chain is driven from `memory` stores rather than `env`, because java
// cannot portably mutate its own environment: a memory store answers the
// same way through the same first-hit rule, and the store this suite has
// to tell apart from the options seat is named, not typed.

package JAVAPACKAGE.sdktest.feature.secrets;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.net.URLDecoder;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ForkJoinPool;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.concurrent.locks.ReentrantLock;
import java.util.function.BiFunction;
import java.util.function.BooleanSupplier;
import java.util.function.Supplier;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestInfo;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Feature;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.SecretsFeature;
import JAVAPACKAGE.feature.secrets.plugin.Definition;
import JAVAPACKAGE.feature.secrets.sekreto.Provider;
import JAVAPACKAGE.sdktest.FeatureHarness.FhLetGo;
import JAVAPACKAGE.sdktest.RunnerSupport;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Json;
import JAVAPACKAGE.utility.Option;

@SuppressWarnings({"unchecked"})
public class SecretsFeatureTest {

  static final String BASE = "http://secrets.test/api";

  // The scheme these clients use, the option it reads its credential from, and
  // the name a store finds it under.
  static final Map<String, Object> SCHEME = scheme();

  static Map<String, Object> scheme() {
    Map<String, Object> pinned = RunnerSupport.keyed(new LinkedHashMap<>());
    return null == pinned ? null : RunnerSupport.schemeOf(pinned);
  }

  static final String CREDID = credid();

  static String credid() {
    List<String> ids = RunnerSupport.slotIds(SCHEME);
    return ids.isEmpty() ? "apikey" : ids.get(0);
  }

  static final String CREDENV = String.join("_", CREDID.split("\\.", -1))
      .toUpperCase(java.util.Locale.ROOT);

  // The credential at its option, for the scheme these clients use.
  static Map<String, Object> cred(Object... values) {
    return RunnerSupport.schemeCredential(SCHEME, values);
  }

  static Object credOption(ProjectNameSDK client) {
    return RunnerSupport.walk(client.options(), RunnerSupport.pathOf(CREDID));
  }

  // Options holding each map's keys, a later map's winning.
  @SafeVarargs
  static Map<String, Object> with(Map<String, Object>... maps) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (Map<String, Object> m : maps) {
      out.putAll(m);
    }
    return out;
  }

  static ProjectNameSDK keyedTest(Map<String, Object> opts) {
    return ProjectNameSDK.testSDK(null, keyed(RunnerSupport.atPath(opts)));
  }

  // Where the credential travels, as the scheme places it, and under the
  // DEFAULT client's auth.name, a header's lower-cased. Read from a default
  // client because a test's auth switched off leaves no name to read.
  static final String CREDIN = credin();

  static String credin() {
    Object auth = null == SCHEME ? null : SCHEME.get("auth");
    Object in = auth instanceof Map ? ((Map<String, Object>) auth).get("in") : null;
    return in instanceof String && !"".equals(in) ? (String) in : "header";
  }

  static final String CREDNAME = credname();

  static String credname() {
    Object auth = RunnerSupport.atHome(keyedTest(null).options()).get("auth");
    Object name = auth instanceof Map ? ((Map<String, Object>) auth).get("name") : null;
    return !(name instanceof String) || "".equals(name) ? "authorization"
        : "header".equals(CREDIN) ? ((String) name).toLowerCase(java.util.Locale.ROOT)
        : (String) name;
  }

  // The credential a request carries where the scheme places it. A request
  // carrying it more than once reads as every copy, joined, so one still
  // holding the refused credential fails.
  static String placed(String url, Map<String, Object> headers) {
    List<String> found = new ArrayList<>();
    if ("query".equals(CREDIN)) {
      int at = null == url ? -1 : url.indexOf('?');
      for (String pair : at < 0 ? new String[0] : url.substring(at + 1).split("&", -1)) {
        String[] kv = pair.split("=", 2);
        if (CREDNAME.equals(URLDecoder.decode(kv[0], StandardCharsets.UTF_8))) {
          found.add(URLDecoder.decode(1 < kv.length ? kv[1] : "", StandardCharsets.UTF_8));
        }
      }
    }
    else if ("cookie".equals(CREDIN)) {
      Object cookie = null == headers ? null : headers.get("cookie");
      for (String piece : String.valueOf(null == cookie ? "" : cookie).split(";")) {
        String[] kv = piece.trim().split("=", 2);
        if (CREDNAME.equals(kv[0])) {
          found.add(1 < kv.length ? kv[1] : "");
        }
      }
    }
    else if (null != headers && headers.containsKey(CREDNAME)) {
      Object v = headers.get(CREDNAME);
      found.add(v instanceof String ? (String) v : "");
    }
    return found.isEmpty() ? null : String.join(", ", found);
  }

  static String credentialOf(Map<String, Object> fetchdef) {
    Object url = fetchdef.get("url");
    Object headers = fetchdef.get("headers");
    return placed(url instanceof String ? (String) url : null,
        headers instanceof Map ? (Map<String, Object>) headers : null);
  }

  // The form prepareAuth writes, from the DEFAULT client's auth: under Basic
  // the token is the key half of the encoded pair, and a prefix is
  // space-joined. The query and the cookie take the key as it is.
  static final Map<String, Object> CREDFORM = credform();

  static Map<String, Object> credform() {
    Object auth = "header".equals(CREDIN)
        ? RunnerSupport.atHome(keyedTest(null).options()).get("auth") : null;
    Map<String, Object> am = auth instanceof Map ? (Map<String, Object>) auth : Map.of();
    Object prefix = am.get("prefix");
    return Map.of("prefix", prefix instanceof String ? prefix : "",
        "basic", "header".equals(CREDIN) && null != SCHEME && "basic".equals(SCHEME.get("kind")));
  }

  // ------------------------------------------------------------------
  // The recording transport: system.fetch for a LIVE client, scripting one
  // status per API call (the last repeating) and a token endpoint for the
  // exchange cases.

  static final class Call {
    final String url;
    final String auth;
    final boolean has;
    final String values;
    final String body;
    final Object redirect;
    final Object ctype;
    final Object authz;
    final Map<String, Object> headers;

    Call(String url, String auth, boolean has, String values, String body, Object redirect,
        Object ctype, Object authz, Map<String, Object> headers) {
      this.url = url;
      this.auth = auth;
      this.has = has;
      this.values = values;
      this.body = body;
      this.redirect = redirect;
      this.ctype = ctype;
      this.authz = authz;
      this.headers = headers;
    }
  }

  static final class Wire implements BiFunction<String, Map<String, Object>, Object> {
    final List<Call> calls = Collections.synchronizedList(new ArrayList<>());
    List<Integer> apistatus = new ArrayList<>(List.of(200));
    List<String> tokens = new ArrayList<>(List.of("ACCESS01", "ACCESS02", "ACCESS03"));
    String tokenpath = "auth/token";
    String respfield = "access_token";
    int issued = 0;
    int apicalls = 0;
    // expires_in on each token, when set; past `tokenok` refreshes the token
    // endpoint answers 500.
    Integer expires = null;
    Integer tokenok = null;
    // The token endpoint answers by its text alone, after a byte-order mark.
    boolean marked = false;

    @Override
    public synchronized Object apply(String url, Map<String, Object> fetchdef) {
      List<String> values = new ArrayList<>();
      Object headers = fetchdef == null ? null : fetchdef.get("headers");
      Object ctype = null;
      Object authz = null;
      Map<String, Object> sent = new LinkedHashMap<>();
      if (headers instanceof Map) {
        Map<String, Object> hm = (Map<String, Object>) headers;
        ctype = hm.get("content-type");
        authz = hm.get("authorization");
        for (Object v : hm.values()) {
          values.add(String.valueOf(v));
        }
        sent.putAll(hm);
      }
      String auth = placed(url, headers instanceof Map ? (Map<String, Object>) headers : null);
      Object bodyRaw = fetchdef == null ? null : fetchdef.get("body");
      calls.add(new Call(url, null == auth ? "" : auth, null != auth, String.join("\n", values),
          bodyRaw instanceof String ? (String) bodyRaw : "",
          fetchdef == null ? null : fetchdef.get("redirect"), ctype, authz, sent));

      if (url.endsWith("/" + tokenpath)) {
        if (tokenok != null && tokenok <= issued) {
          return response(500, new LinkedHashMap<>());
        }
        String token = tokens.get(Math.min(issued, tokens.size() - 1));
        issued++;
        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put(respfield, token);
        if (expires != null) {
          payload.put("expires_in", expires);
        }
        if (marked) {
          return map("status", 200, "body", "\uFEFF{\"" + respfield + "\":\"" + token + "\"}");
        }
        return response(200, payload);
      }

      int status = apistatus.get(Math.min(apicalls, apistatus.size() - 1));
      apicalls++;
      Map<String, Object> payload = new LinkedHashMap<>();
      payload.put("ok", status < 400);
      return response(status, payload);
    }

    static Map<String, Object> response(int status, Map<String, Object> payload) {
      final Object body = payload;
      Map<String, Object> out = new LinkedHashMap<>();
      out.put("status", status);
      out.put("statusText", "OK");
      out.put("headers", new LinkedHashMap<String, Object>());
      out.put("json", (Supplier<Object>) () -> body);
      return out;
    }

    // The calls that did NOT go to the token endpoint.
    List<Call> api() {
      List<Call> out = new ArrayList<>();
      synchronized (calls) {
        for (Call c : calls) {
          if (!c.url.endsWith("/" + tokenpath)) {
            out.add(c);
          }
        }
      }
      return out;
    }

    List<Call> token() {
      List<Call> out = new ArrayList<>();
      synchronized (calls) {
        for (Call c : calls) {
          if (c.url.endsWith("/" + tokenpath)) {
            out.add(c);
          }
        }
      }
      return out;
    }

    // What went out, for a failure message that names the leak rather than
    // just its count.
    String leak() {
      List<String> out = new ArrayList<>();
      for (Call c : api()) {
        out.add(c.url + " auth=" + (c.has ? "\"" + c.auth + "\"" : "<absent>"));
      }
      return String.join(", ", out);
    }
  }

  // ------------------------------------------------------------------
  // Support.

  // The header value prepareAuth writes for a token.
  static String credential(String token, String secret) {
    String value = Boolean.TRUE.equals(CREDFORM.get("basic"))
        ? Base64.getEncoder().encodeToString((token + ":" + secret).getBytes(StandardCharsets.UTF_8))
        : token;
    String prefix = (String) CREDFORM.get("prefix");
    return "".equals(prefix) ? value : prefix + " " + value;
  }

  static void credentialIs(String header, String token) {
    credentialIs(header, token, "");
  }

  static void credentialIs(String header, String token, String secret) {
    assertEquals(credential(token, secret), header,
        "expected the " + CREDIN + " " + CREDNAME + " to carry " + token);
  }

  static Map<String, Object> map(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i + 1 < kv.length; i += 2) {
      out.put((String) kv[i], kv[i + 1]);
    }
    return out;
  }

  // `allow.op` is named explicitly: a project that narrows the default set
  // would otherwise turn the raw cases into a false RED (the control leg
  // refused before it reached the transport), and the rule under test lives
  // at the transport, downstream of the allow gate either way.
  static Map<String, Object> allow() {
    return map("op",
        List.of("direct", "graphql", "load", "list", "create", "update", "patch", "remove"));
  }

  // A LIVE client wired to the recording transport, with raw access
  // allowed.
  static ProjectNameSDK liveClient(Wire wire, Map<String, Object> extra) {
    Map<String, Object> opts = map(
        "base", BASE,
        "allow", allow(),
        "system", map("fetch", wire));
    if (extra != null) {
      opts.putAll(extra);
    }
    return withSecrets(opts, ProjectNameSDK::new);
  }

  // Construct the client, and ADOPT the feature through the `extend` seam
  // ONLY when the generated config did not already install it.
  //
  // When this SDK was generated with `secrets` model-ACTIVE the ordinary
  // factory path builds the instance, and adding a second through extend
  // would DOUBLE the feature: two transport wraps, two resolutions, and a
  // token refresh the assertions cannot account for. When the model
  // declares the feature but leaves it off, Config.makeFeature has no case
  // for it and extend is the only way in - which is what keeps this suite
  // meaningful in a tree that carries the source without switching it on.
  // (The go donor's withSecrets, same guard, same reason.)
  static ProjectNameSDK withSecrets(Map<String, Object> opts,
      java.util.function.Function<Map<String, Object>, ProjectNameSDK> build) {
    Map<String, Object> pinned = keyed(RunnerSupport.atPath(opts));
    ProjectNameSDK client = build.apply(pinned);
    if (featureOf(client) != null) {
      return client;
    }
    Map<String, Object> adopted = new LinkedHashMap<>(pinned);
    adopted.put("extend", List.of(new SecretsFeature()));
    return RunnerSupport.extendedClient(adopted, build);
  }

  // The secrets feature options: active, with the given provider chain.
  static Map<String, Object> secretsOpts(List<Object> providers, Object... extra) {
    Map<String, Object> fopts = map("active", true, "providers", providers);
    for (int i = 0; i + 1 < extra.length; i += 2) {
      fopts.put((String) extra[i], extra[i + 1]);
    }
    return map("feature", map("secrets", fopts));
  }

  // The live feature, dug back out of the client for assertions against
  // its Sekreto instance and its resolved credential.
  //
  // A null here is a real failure to REPORT, never a reason to skip - a
  // skipped fail-closed test is exactly the hole this suite exists to
  // close. withSecrets below has already tried both ways in.
  static SecretsFeature featureOf(ProjectNameSDK client) {
    for (Feature f : client.features) {
      if (f instanceof SecretsFeature) {
        return (SecretsFeature) f;
      }
    }
    return null;
  }

  static SecretsFeature requireFeature(ProjectNameSDK client) {
    SecretsFeature f = featureOf(client);
    assertNotNull(f, "the secrets feature is not installed on this client:"
        + " neither the generated config nor the `extend` seam produced one"
        + " (options.extend is dropped when the optspec does not declare it)");
    return f;
  }

  // driveEntityOpUntil performs real entity operations - the path that
  // runs the whole pipeline - until `stop` reports the observable state a
  // test is waiting for. Each op's own outcome is irrelevant (no seeded
  // data, a scripted response); an op may fail BEFORE the transport, which is
  // why several may need driving. The calls are read off the SDK's config,
  // because this file is a TEMPLATE and no project's entity names are known
  // here.
  static void driveEntityOpUntil(ProjectNameSDK client, String what, BooleanSupplier stop) {
    List<Runnable> calls = RunnerSupport.calls(client);
    Assumptions.assumeFalse(calls.isEmpty(), RunnerSupport.UNCALLED);
    for (Runnable call : calls) {
      try {
        call.run();
      }
      catch (RuntimeException err) {
        lasterr.set(err);
      }

      if (stop.getAsBoolean()) {
        return;
      }
    }

    fail("no entity operation " + what + " - nothing to assert on");
  }

  // The last error an entity op raised, for the fail-closed cases that
  // assert on the PROVIDER'S OWN message.
  static final ThreadLocal<RuntimeException> lasterr = new ThreadLocal<>();

  static void driveEntityOp(ProjectNameSDK client, Wire wire) {
    int before = wire.api().size();
    driveEntityOpUntil(client, "reached the transport", () -> before < wire.api().size());
  }

  // A sekreto Provider built in code: the interface is two methods, and a
  // null lookup is a MISS.
  static final class TestProvider implements Provider {
    final java.util.function.Function<String, String> fn;
    final List<String> asked = Collections.synchronizedList(new ArrayList<>());

    TestProvider(java.util.function.Function<String, String> fn) {
      this.fn = fn;
    }

    @Override
    public String lookup(String name) {
      asked.add(name);
      return fn.apply(name);
    }

    @Override
    public String describe() {
      return "custom:test";
    }
  }

  static final String BROKENMSG = "vault unreachable";

  static Provider brokenProvider() {
    return new TestProvider((name) -> {
      throw new IllegalStateException(BROKENMSG);
    });
  }

  static Provider workingProvider(String value) {
    return new TestProvider((name) -> CREDID.equals(name) ? value : null);
  }

  static Map<String, Object> memoryStore(String name, String key, String value) {
    return map("kind", "memory", "name", name, "values", map(key, value));
  }

  // Read from the config, never from a probe: an SDK whose config declares no
  // auth places no credential, and these tests assert on the one it places.
  // The auth-off test asserts it places none.
  @BeforeEach
  public void placesCredential(TestInfo test) {
    if (test.getTestMethod().map(m -> m.getName().startsWith("authOff_")).orElse(false)) {
      return;
    }
    Map<String, Object> options =
        RunnerSupport.atHome(Helpers.toMapAny(Config.sharedConfig().get("options")));
    Assumptions.assumeTrue(null != options && options.containsKey("auth"),
        "this SDK's config declares no auth, so it places no credential");
    Assumptions.assumeTrue(null != RunnerSupport.keyed(null), RunnerSupport.UNKEYED);
  }

  // Where the API's scheme signs, each client is pinned to one placing a key.
  static Map<String, Object> keyed(Map<String, Object> opts) {
    Map<String, Object> pinned = RunnerSupport.keyed(opts);
    return null == pinned ? opts : pinned;
  }

  // Where a scheme places its credential.
  static String placement(Map<String, Object> scheme) {
    Object auth = null == scheme ? null : scheme.get("auth");
    Object in = auth instanceof Map ? ((Map<String, Object>) auth).get("in") : null;
    return in instanceof String && !"".equals(in) ? (String) in : "header";
  }

  // ------------------------------------------------------------------
  // The feature-inactive baseline: bit-identical behaviour.

  @Test
  public void inactive_theCredentialOptionBehavesExactlyAsBefore() {
    ProjectNameSDK client = keyedTest(with(cred("OPTKEY01"),
        map("feature", map("secrets", map("active", false)))));

    Map<String, Object> fetchdef = client.prepare(map("path", "/"));
    credentialIs(credentialOf(fetchdef), "OPTKEY01");

    assertNull(featureOf(client),
        "the feature is switched off: it must not be installed");
  }

  @Test
  public void inactive_noCredentialOptionMeansNoCredentialHeader() {
    ProjectNameSDK client = keyedTest(map(
        "feature", map("secrets", map("active", false))));

    Map<String, Object> fetchdef = client.prepare(map("path", "/"));
    String found = credentialOf(fetchdef);
    assertNull(found, "unexpected " + CREDIN + " " + CREDNAME + ": " + found);
  }

  // ------------------------------------------------------------------
  // Active: the provider chain, driven through real entity operations.

  @Test
  public void active_theCredentialOptionStillWinsOverTheChain() {
    Wire wire = new Wire();
    Map<String, Object> opts = secretsOpts(
        List.of(memoryStore("envlike", CREDENV, "CHAINKEY01")));
    opts.putAll(cred("OPTKEY01"));
    ProjectNameSDK client = liveClient(wire, opts);

    driveEntityOp(client, wire);
    credentialIs(wire.api().get(0).auth, "OPTKEY01");

    // The explicit option is a real store, not a special case: a directed
    // read names it like any other.
    assertEquals("OPTKEY01",
        requireFeature(client).sekreto().getfrom("options", CREDID),
        "the explicit credential must be a real `options` store in the chain");
  }

  @Test
  public void active_anOmittedCredentialDefersToTheChainAtTheTransportSeam() {
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(memoryStore("envlike", CREDENV, "CHAINKEY02"))));

    // Before any op, nothing has been resolved.
    assertEquals("", credOption(client),
        "the credential resolved before any operation");

    driveEntityOp(client, wire);

    // Resolution happens AT THE TRANSPORT - the one seam every wire path
    // crosses - so the credential is ON THE WIRE, not merely resolved.
    // java holds it in FEATURE STATE and injects it there; the shared
    // options map is never mutated (it stays raced-read-safe for every
    // concurrent operation), so the state assertion reads the feature.
    credentialIs(wire.api().get(0).auth, "CHAINKEY02");
    assertEquals("CHAINKEY02", requireFeature(client).credential());
    assertEquals("", credOption(client),
        "the shared options map must stay unwritten");
  }

  @Test
  public void active_aResolvedKeyIsPlacedAsPrepareAuthPlacesItTheSecretKept() {
    Wire wire = new Wire();
    Map<String, Object> opts = secretsOpts(List.of(memoryStore("envlike", CREDENV, "ENVKEY04")));
    opts.putAll(cred(null, "PASS01"));
    ProjectNameSDK client = liveClient(wire, opts);

    driveEntityOp(client, wire);
    credentialIs(wire.api().get(0).auth, "ENVKEY04", "PASS01");
  }

  @Test
  public void active_customProviderObjectsAreAcceptedVerbatim() {
    Wire wire = new Wire();
    TestProvider provider = new TestProvider(
        (name) -> CREDID.equals(name) ? "CUSTOM01" : null);
    ProjectNameSDK client = liveClient(wire, secretsOpts(List.of(provider)));

    driveEntityOp(client, wire);
    credentialIs(wire.api().get(0).auth, "CUSTOM01");
    // Each record of the scheme, by its own id.
    assertEquals(RunnerSupport.slotIds(SCHEME), provider.asked,
        "the custom provider was asked " + provider.asked);
  }

  @Test
  public void active_aMissEverywhereLeavesTheHeaderOff() {
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(memoryStore("envlike", "SOMETHINGELSE", "x"))));

    driveEntityOp(client, wire);
    Call call = wire.api().get(0);
    assertFalse(call.has,
        "a chain MISS must fall through to an unauthenticated request,"
        + " got header \"" + call.auth + "\"");
  }

  // ------------------------------------------------------------------
  // FAIL CLOSED. sekreto's miss-vs-error invariant: a MISS falls through
  // to the next provider, an ERROR does not. A broken vault must never
  // degrade into an unauthenticated request.
  //
  // Each case proves its own counter FIRST, with the same construction and
  // a WORKING provider: one request must reach the recording transport
  // carrying the resolved credential. Only then does a zero from the
  // broken provider mean REFUSED rather than UNWIRED. And the failure is
  // matched on the PROVIDER'S OWN message, so an unrelated failure (a
  // missing route, a blocked op) cannot stand in for fail-closed.

  @Test
  public void active_aProviderErrorFailsTheEntityOpAndNothingReachesTheWire() {
    // CONTROL FIRST, so the zero below is known to be observable at all.
    Wire control = new Wire();
    ProjectNameSDK ok = liveClient(control,
        secretsOpts(List.of(workingProvider("RAWKEY01"))));
    driveEntityOp(ok, control);
    assertEquals(1, control.api().size(),
        "the control request never reached system.fetch, so this test cannot"
        + " observe a request going out at all");
    credentialIs(control.api().get(0).auth, "RAWKEY01");

    // THE RULE.
    Wire wire = new Wire();
    TestProvider broken = (TestProvider) brokenProvider();
    ProjectNameSDK client = liveClient(wire, secretsOpts(List.of(broken)));

    lasterr.set(null);
    driveEntityOpUntil(client, "consulted the chain", () -> 0 < broken.asked.size());

    assertEquals(0, wire.api().size(),
        "a request must not go out unauthenticated because a provider broke,"
        + " but one reached the transport: " + wire.leak());

    RuntimeException err = lasterr.get();
    assertNotNull(err, "the entity op must fail when the chain breaks");
    assertTrue(String.valueOf(err.getMessage()).contains(BROKENMSG),
        "the failure must carry the provider's own message (" + BROKENMSG
        + "), got: " + err.getMessage());
  }

  @Test
  public void active_aProviderErrorFailsDirectRatherThanSending() {
    // CONTROL FIRST.
    Wire control = new Wire();
    Map<String, Object> res = liveClient(control,
        secretsOpts(List.of(workingProvider("RAWKEY01"))))
        .direct(map("path", "/thing"));
    assertTrue(Boolean.TRUE.equals(res.get("ok")),
        "the control request failed: " + res.get("err"));
    assertEquals(1, control.api().size(),
        "the control request never reached system.fetch, so this test cannot"
        + " observe a request going out at all");
    credentialIs(control.api().get(0).auth, "RAWKEY01");

    // THE RULE. direct() runs NO feature hook at all: if resolution lived
    // only in a PreSpec hook this would send an unauthenticated request
    // and never notice.
    Wire wire = new Wire();
    Map<String, Object> out = liveClient(wire, secretsOpts(List.of(brokenProvider())))
        .direct(map("path", "/thing"));

    assertEquals(0, wire.api().size(),
        "a request must not go out unauthenticated because a provider broke,"
        + " but one reached the transport: " + wire.leak());
    assertFalse(Boolean.TRUE.equals(out.get("ok")),
        "a broken chain must refuse the raw path fail-closed");
    assertTrue(String.valueOf(errMessage(out)).contains(BROKENMSG),
        "the refusal must carry the provider's own message (" + BROKENMSG
        + "), got: " + errMessage(out));
  }

  @Test
  public void active_aProviderErrorFailsGraphqlRatherThanSending() {
    // CONTROL FIRST.
    Wire control = new Wire();
    Map<String, Object> res = liveClient(control,
        secretsOpts(List.of(workingProvider("RAWKEY01"))))
        .graphql("{ thing }", null, null);
    assertTrue(Boolean.TRUE.equals(res.get("ok")),
        "the control request failed: " + res.get("err"));
    assertEquals(1, control.api().size(),
        "the control request never reached system.fetch, so this test cannot"
        + " observe a request going out at all");
    credentialIs(control.api().get(0).auth, "RAWKEY01");

    // THE RULE.
    Wire wire = new Wire();
    Map<String, Object> out = liveClient(wire, secretsOpts(List.of(brokenProvider())))
        .graphql("{ thing }", null, null);

    assertEquals(0, wire.api().size(),
        "a graphql request must not go out unauthenticated,"
        + " but one reached the transport: " + wire.leak());
    assertFalse(Boolean.TRUE.equals(out.get("ok")),
        "a broken chain must refuse graphql fail-closed");
    assertTrue(String.valueOf(errMessage(out)).contains(BROKENMSG),
        "the refusal must carry the provider's own message (" + BROKENMSG
        + "), got: " + errMessage(out));
  }

  // ------------------------------------------------------------------
  // FAIL CLOSED ON A CONSTRUCTION FAILURE. The chain a project configures
  // can be wrong before a single lookup happens: a provider kind that does
  // not exist, or one whose plugin group the model did not select, and
  // sekreto's constructor refuses it. java's init() cannot fail the client
  // construction the way ts's throwing init does, so it HOLDS that error
  // and the transport gate refuses to send.
  //
  // That gate is worth exactly as much as the seam it lives behind: an
  // init() that returns early on the construction failure never installs
  // the wrapper, and a misconfigured chain then sends ordinary
  // UNAUTHENTICATED requests while the held error is read by nothing. The
  // three cases below are the three wire paths - the entity pipeline,
  // direct() and graphql() - each with its own CONTROL leg, so a zero
  // means REFUSED and not UNWIRED.

  // A provider kind sekreto has never heard of: its constructor throws
  // before this feature has a Sekreto at all.
  static final String UNKNOWNKIND = "unknown provider kind: nosuchkind";

  static List<Object> misconfiguredChain() {
    return List.of(map("kind", "nosuchkind", "name", "broken"));
  }

  static boolean saysUnknownKind(Object err) {
    String msg = err instanceof Throwable
        ? String.valueOf(((Throwable) err).getMessage()) : String.valueOf(err);
    return msg.contains(UNKNOWNKIND);
  }

  @Test
  public void active_aConstructionFailureFailsTheEntityOpAndNothingReachesTheWire() {
    // CONTROL FIRST, so the zero below is known to be observable at all.
    Wire control = new Wire();
    ProjectNameSDK ok = liveClient(control,
        secretsOpts(List.of(workingProvider("INITKEY01"))));
    driveEntityOp(ok, control);
    assertEquals(1, control.api().size(),
        "the control request never reached system.fetch, so this test cannot"
        + " observe a request going out at all");
    credentialIs(control.api().get(0).auth, "INITKEY01");

    // THE RULE.
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(misconfiguredChain()));

    // The feature must still be INSTALLED: a construction failure that
    // silently uninstalls the feature is the same fail-open by another
    // route, and nothing downstream would be gating anything.
    requireFeature(client);

    lasterr.set(null);
    // Stop on EITHER outcome - the refusal we want, or a request going out,
    // which is the failure this test exists to catch. Stopping only on the
    // refusal would report "nothing to assert on" for the leak.
    driveEntityOpUntil(client, "refused the operation or sent one",
        () -> 0 < wire.api().size() || saysUnknownKind(lasterr.get()));

    assertEquals(0, wire.api().size(),
        "a misconfigured chain sent an UNAUTHENTICATED request: " + wire.leak());

    RuntimeException err = lasterr.get();
    assertNotNull(err, "the entity op must fail when the chain cannot be built");
    assertTrue(saysUnknownKind(err),
        "the refusal must carry sekreto's own message (" + UNKNOWNKIND
        + "), got: " + err.getMessage());
  }

  @Test
  public void active_aConstructionFailureFailsDirectRatherThanSending() {
    // CONTROL FIRST.
    Wire control = new Wire();
    Map<String, Object> res = liveClient(control,
        secretsOpts(List.of(workingProvider("INITKEY01"))))
        .direct(map("path", "/thing"));
    assertTrue(Boolean.TRUE.equals(res.get("ok")),
        "the control request failed: " + res.get("err"));
    assertEquals(1, control.api().size(),
        "the control request never reached system.fetch, so this test cannot"
        + " observe a request going out at all");
    credentialIs(control.api().get(0).auth, "INITKEY01");

    // THE RULE. direct() runs no feature hook at all, so the ONLY thing
    // that can refuse it is the transport wrapper - the one init() skips
    // when it returns early on the construction failure.
    Wire wire = new Wire();
    Map<String, Object> out = liveClient(wire, secretsOpts(misconfiguredChain()))
        .direct(map("path", "/thing"));

    assertEquals(0, wire.api().size(),
        "a misconfigured chain sent an UNAUTHENTICATED direct request: " + wire.leak());
    assertFalse(Boolean.TRUE.equals(out.get("ok")),
        "a chain that could not be built must refuse the raw path fail-closed");
    assertTrue(saysUnknownKind(out.get("err")),
        "the refusal must carry sekreto's own message (" + UNKNOWNKIND
        + "), got: " + errMessage(out));
  }

  @Test
  public void active_aConstructionFailureFailsGraphqlRatherThanSending() {
    // CONTROL FIRST.
    Wire control = new Wire();
    Map<String, Object> res = liveClient(control,
        secretsOpts(List.of(workingProvider("INITKEY01"))))
        .graphql("{ thing }", null, null);
    assertTrue(Boolean.TRUE.equals(res.get("ok")),
        "the control request failed: " + res.get("err"));
    assertEquals(1, control.api().size(),
        "the control request never reached system.fetch, so this test cannot"
        + " observe a request going out at all");
    credentialIs(control.api().get(0).auth, "INITKEY01");

    // THE RULE.
    Wire wire = new Wire();
    Map<String, Object> out = liveClient(wire, secretsOpts(misconfiguredChain()))
        .graphql("{ thing }", null, null);

    assertEquals(0, wire.api().size(),
        "a misconfigured chain sent an UNAUTHENTICATED graphql request: " + wire.leak());
    assertFalse(Boolean.TRUE.equals(out.get("ok")),
        "a chain that could not be built must refuse graphql fail-closed");
    assertTrue(saysUnknownKind(out.get("err")),
        "the refusal must carry sekreto's own message (" + UNKNOWNKIND
        + "), got: " + errMessage(out));
  }

  static String errMessage(Map<String, Object> res) {
    Object err = res.get("err");
    if (err instanceof Throwable) {
      return String.valueOf(((Throwable) err).getMessage());
    }
    return String.valueOf(err);
  }

  // A failed resolution is never cached: holding it would mean a transient
  // vault outage poisoned the client permanently, every later operation
  // failing with the original error long after the vault recovered.
  @Test
  public void active_aProviderRecoversAfterATransientFailure() {
    final int[] calls = {0};
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(new TestProvider((name) -> {
          calls[0]++;
          if (1 == calls[0]) {
            throw new IllegalStateException(BROKENMSG);
          }
          return CREDID.equals(name) ? "RECOVERED01" : null;
        }))));

    driveEntityOpUntil(client, "consulted the chain", () -> 0 < calls[0]);
    assertEquals(0, wire.api().size(), "the first op must not reach the wire");

    driveEntityOp(client, wire);
    credentialIs(wire.api().get(0).auth, "RECOVERED01");
  }

  // Makes a call on a thread of its own, or on a worker of a pool, as a
  // parallel stream does. A lookup of the chain leaves only the second.
  static Thread calling(boolean pooled, Runnable call) throws InterruptedException {
    if (!pooled) {
      Thread thread = new Thread(call);
      thread.start();
      return thread;
    }
    ForkJoinPool pool = new ForkJoinPool(1);
    AtomicReference<Thread> worker = new AtomicReference<>();
    CountDownLatch begun = new CountDownLatch(1);
    pool.execute(() -> {
      worker.set(Thread.currentThread());
      begun.countDown();
      try {
        call.run();
      }
      finally {
        pool.shutdown();
      }
    });
    assertTrue(begun.await(10, TimeUnit.SECONDS), "the pool never ran the call");
    return worker.get();
  }

  // A provider that hangs, as a child process can, ends with the call that
  // asked it once that call's thread is interrupted. The next call asks again.
  @Test
  public void active_anInterruptEndsTheLookupOfItsCall() throws InterruptedException {
    for (boolean pooled : new boolean[] {false, true}) {
      CountDownLatch asked = new CountDownLatch(1);
      AtomicBoolean ended = new AtomicBoolean();
      Wire wire = new Wire();
      ProjectNameSDK client = liveClient(wire, secretsOpts(
          List.of(new TestProvider((name) -> {
            if (0 < asked.getCount()) {
              asked.countDown();
              try {
                Thread.sleep(20000);
              }
              catch (InterruptedException e) {
                ended.set(true);
                throw new IllegalStateException(BROKENMSG);
              }
            }
            return CREDID.equals(name) ? "RECOVERED01" : null;
          }))));

      Thread call = calling(pooled, () -> client.direct(map("path", "/one")));
      assertTrue(asked.await(10, TimeUnit.SECONDS), "the chain was not asked");
      call.interrupt();
      call.join(10000);
      assertTrue(ended.get(), "the lookup outlived its call, on a worker of a pool: " + pooled);
      assertEquals(0, wire.api().size(), "the interrupted call must not reach the wire");

      client.direct(map("path", "/two"));
      credentialIs(wire.api().get(0).auth, "RECOVERED01");
    }
  }

  // A provider finds the class loader that a server set for the call, and its
  // inheritable locals, on whatever thread it is asked.
  @Test
  public void active_aProviderFindsTheClassLoaderOfItsCall() throws InterruptedException {
    InheritableThreadLocal<String> local = new InheritableThreadLocal<>();
    ClassLoader loader = new ClassLoader(getClass().getClassLoader()) {};
    for (boolean pooled : new boolean[] {false, true}) {
      AtomicBoolean found = new AtomicBoolean();
      Wire wire = new Wire();
      ProjectNameSDK client = liveClient(wire, secretsOpts(
          List.of(new TestProvider((name) -> {
            found.set(loader == Thread.currentThread().getContextClassLoader());
            return CREDID.equals(name) ? "KEY-" + local.get() : null;
          }))));

      calling(pooled, () -> {
        Thread.currentThread().setContextClassLoader(loader);
        local.set("LOCAL01");
        client.direct(map("path", "/one"));
      }).join(10000);
      assertTrue(found.get(), "another class loader, on a worker of a pool: " + pooled);
      credentialIs(wire.api().get(0).auth, "KEY-LOCAL01");
    }
  }

  // A program may hold a lock while it calls that its provider takes, or its
  // own fetch during a refresh: both run on the call's thread.
  @Test
  public void active_aLookupAndARefreshMayTakeALockOfTheirCall() throws InterruptedException {
    ReentrantLock held = new ReentrantLock();
    List<String> took = Collections.synchronizedList(new ArrayList<>());
    java.util.function.Consumer<String> take = (who) -> {
      try {
        if (held.tryLock(5, TimeUnit.SECONDS)) {
          took.add(who);
          held.unlock();
        }
      }
      catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    };
    Wire wire = new Wire();
    BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
      take.accept(url.endsWith("/" + wire.tokenpath) ? "the refresh" : "the request");
      return wire.apply(url, fetchdef);
    };
    Map<String, Object> opts = secretsOpts(List.of(new TestProvider((name) -> {
      take.accept("the lookup");
      return "REFRESH_TOKEN".equalsIgnoreCase(name) ? "REFRESH01" : null;
    })), "name", "refresh_token", "exchange", map("active", true));
    opts.put("system", map("fetch", fetch));
    ProjectNameSDK client = liveClient(wire, opts);

    calling(false, () -> {
      held.lock();
      try {
        client.direct(map("path", "/one"));
      }
      finally {
        held.unlock();
      }
    }).join(20000);
    assertTrue(took.containsAll(List.of("the lookup", "the refresh", "the request")),
        "only these got the lock that their call holds: " + took);
    credentialIs(wire.api().get(0).auth, "ACCESS01");
  }

  // What a provider throws reaches the program as it is, a checked exception
  // that it did not declare included.
  @Test
  public void active_anUndeclaredExceptionOfAProviderKeepsItsType() throws InterruptedException {
    for (boolean pooled : new boolean[] {false, true}) {
      ProjectNameSDK client = liveClient(new Wire(), secretsOpts(
          List.of(new TestProvider((name) -> SecretsFeatureTest.<RuntimeException>undeclared()))));
      AtomicReference<Throwable> raised = new AtomicReference<>();
      calling(pooled, () -> {
        try {
          client.direct(map("path", "/one"));
        }
        catch (Throwable e) {
          raised.set(e);
        }
      }).join(10000);
      assertTrue(raised.get() instanceof IOException,
          "raised on a worker of a pool: " + pooled + ": " + raised.get());
    }
  }

  @SuppressWarnings("unchecked")
  private static <E extends Throwable> String undeclared() throws E {
    throw (E) new IOException(BROKENMSG);
  }

  // `cache: false` is documented as "every resolve asks the chain again".
  @Test
  public void active_cacheFalseAsksTheChainOnEveryRequest() {
    final int[] calls = {0};
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(new TestProvider((name) -> {
          calls[0]++;
          return "KEY" + calls[0];
        })),
        "cache", false));

    client.direct(map("path", "/one"));
    client.direct(map("path", "/two"));

    assertTrue(1 < calls[0],
        "the chain was asked once and cached, despite cache: false");
  }

  // With `cache: false`, a provider that answered once and then reports a
  // MISS (a revoked secret) must RETRACT the credential: the wire must
  // stop carrying it.
  @Test
  public void active_anUncachedMissRetractsTheCredential() {
    final boolean[] have = {true};
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(new TestProvider((name) -> have[0] && CREDID.equals(name) ? "REVOCABLE01" : null)),
        "cache", false));

    client.direct(map("path", "/one"));
    credentialIs(wire.api().get(0).auth, "REVOCABLE01");

    have[0] = false;
    client.direct(map("path", "/two"));

    Call last = wire.api().get(wire.api().size() - 1);
    assertFalse(last.has && !"".equals(last.auth),
        "after the chain reports a miss the retracted credential must not go out;"
        + " the wire saw \"" + last.auth + "\"");
  }

  // A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this
  // feature used to override from the layer above.
  //
  // DEFAULT caching here, which is the whole point: `cache: true` is about
  // holding a HIT, and keeping the settled resolution after a miss meant
  // the chain was never asked again for the life of the client. A secret
  // provisioned after startup (a mounted file, a vault policy granted a
  // minute late) was invisible forever, and the only workaround was giving
  // up hit caching entirely.
  @Test
  public void active_aCachedMissIsReasked() {
    final boolean[] present = {false};
    final int[] calls = {0};
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(new TestProvider((name) -> {
          if (!CREDID.equals(name)) {
            return null;
          }
          calls[0]++;
          return present[0] ? "LATEKEY01" : null;
        }))));

    client.direct(map("path", "/one"));
    Call first = wire.api().get(0);
    assertFalse(first.has && !"".equals(first.auth),
        "the chain has nothing yet, so no credential should go out");

    int asked = calls[0];
    assertTrue(0 < asked);

    // The secret is provisioned while the client is live.
    present[0] = true;
    client.direct(map("path", "/two"));

    credentialIs(wire.api().get(wire.api().size() - 1).auth, "LATEKEY01");
    assertTrue(asked < calls[0],
        "the MISS was cached: a secret that appears later can never be picked up");
  }

  // The other half of the same rule: a HIT is still cached by default, so
  // the fix above must not turn every request into a chain walk.
  @Test
  public void active_aCachedHitIsKept() {
    final int[] calls = {0};
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(new TestProvider((name) -> {
          if (!CREDID.equals(name)) {
            return null;
          }
          calls[0]++;
          return "STABLEKEY01";
        }))));

    client.direct(map("path", "/one"));
    client.direct(map("path", "/two"));

    assertEquals(1, calls[0],
        "a hit must be cached under the default cache: true");
  }

  // auth.active false - the documented way to disable auth outright, which
  // prepareAuth honours before it ever reads the credential.
  @Test
  public void active_authSwitchedOffSuppressesTheCredentialChainOrNoChain() {
    Wire wire = new Wire();
    Map<String, Object> opts = secretsOpts(
        List.of(memoryStore("envlike", CREDENV, "CHAINKEY03")));
    opts.putAll(cred("OPTKEY01"));
    opts.put("auth", map("active", false));
    ProjectNameSDK client = liveClient(wire, opts);

    client.direct(map("path", "/thing"));

    // Nothing on the wire, even though the chain would have resolved.
    Call call = wire.api().get(0);
    assertFalse(call.has,
        "auth switched off must suppress the credential, got header \"" + call.auth + "\"");

    // The switch survives option validation.
    assertEquals(Boolean.FALSE,
        RunnerSupport.walk(client.options(), RunnerSupport.pathOf("auth.active")),
        "auth.active must stay false");
  }

  @Test
  public void active_secretNameIsConfigurable() {
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(memoryStore("envlike", "API_TOKEN", "TOKKEY01")),
        "name", "api.token"));

    client.direct(map("path", "/thing"));
    credentialIs(wire.api().get(0).auth, "TOKKEY01");
  }

  @Test
  public void active_sekretoIsLiveForArbitrarySecretsAndRedaction() {
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(map("kind", "memory", "values", map("DB_PASSWORD", "dbpass01")))));

    SecretsFeature f = requireFeature(client);
    assertEquals("dbpass01", f.sekreto().get("db.password"));
    assertEquals("the password is [redacted], keep it safe",
        f.sekreto().redact("the password is dbpass01, keep it safe"));
  }

  // THE PROVIDER VOCABULARY IS NON-EMPTY.
  //
  // Upstream sekreto retired its self-registration registry: a kind not
  // passed in the `plugins` option is UNKNOWN to that Sekreto. So the
  // model's choice of plugin groups IS this SDK's provider vocabulary, and
  // the wiring that carries it - Config.featurePlugins, emitted from the
  // model's per-target `def` map - has exactly one observable failure:
  // every kind refused at runtime while every test that uses only built-in
  // kinds stays green.
  //
  // Conditional on the group being SELECTED, because this file ships to
  // projects that take the feature without the `vault` group. The probe is
  // Config's own declaration list rather than the class file's presence:
  // for a flat-container target the plugin sources are copied whether or
  // not a group is on, so a file on disk is not evidence that the model
  // asked for its kind.
  //
  // Not circular. featurePlugins saying `hashicorp` is DECLARED is the
  // precondition; what is asserted is that a chain NAMING that kind
  // actually builds - which is the failure this exists for: the
  // definitions generated but never threaded into Sekreto's `plugins`
  // option, so the SDK carries every plugin its model selected and refuses
  // every one of their kinds at runtime, while every test using only
  // built-in kinds stays green.
  @Test
  public void active_aSelectedPluginKindIsInTheSdkVocabulary() {
    boolean declared = false;
    for (Object d : Config.featurePlugins("secrets")) {
      if (d instanceof Definition && "hashicorp".equals(((Definition) d).name)) {
        declared = true;
      }
    }
    if (!declared) {
      // No vault group in this project's model: nothing to assert.
      return;
    }

    // Construction is where an unknown kind is REFUSED, so the Sekreto
    // being built at all IS the regression check. The memory store comes
    // FIRST and holds every record the set asks for, so sekreto's first-hit
    // rule answers from it and the vault is never contacted - the kind has
    // to be declarable, not reachable.
    List<String> slots = RunnerSupport.slotIds(SCHEME);
    List<String> ids = new ArrayList<>(List.of(CREDID));
    ids.addAll(slots.subList(Math.min(1, slots.size()), slots.size()));
    Map<String, Object> held = new LinkedHashMap<>();
    for (int i = 0; i < ids.size(); i++) {
      held.put(envOf(ids.get(i)), "VOCAB0" + (i + 1));
    }
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(List.of(
        map("kind", "memory", "values", held),
        map("kind", "hashicorp", "addr", "https://vault.test", "token", "x"))));

    Map<String, Object> res = client.direct(map("path", "/thing"));
    assertTrue(Boolean.TRUE.equals(res.get("ok")),
        "the chain naming a selected plugin kind must build: " + res.get("err"));
    credentialIs(wire.api().get(0).auth, "VOCAB01", 1 < ids.size() ? "VOCAB02" : "");
  }

  // ------------------------------------------------------------------
  // ACCESS-TOKEN EXCHANGE.
  //
  // What the chain resolves is a REFRESH token, which is POSTed to a token
  // endpoint for a short-lived ACCESS token; the access token is what the
  // credential header carries; and when the API answers 401 the client
  // refreshes it and tries the same request again, once.

  static Map<String, Object> exchangeOpts(Object... extra) {
    Map<String, Object> x = map("active", true);
    for (int i = 0; i + 1 < extra.length; i += 2) {
      x.put((String) extra[i], extra[i + 1]);
    }
    return secretsOpts(
        List.of(memoryStore("envlike", "REFRESH_TOKEN", "REFRESH01")),
        "name", "refresh_token",
        "exchange", x);
  }

  @Test
  public void exchange_anAnswerOfItsTextAloneIsReadPastAByteOrderMark() {
    Wire wire = new Wire();
    wire.marked = true;
    liveClient(wire, exchangeOpts()).direct(map("path", "/thing"));

    assertEquals(1, wire.api().size());
    credentialIs(wire.api().get(0).auth, "ACCESS01");
  }

  @Test
  public void exchange_refreshRefreshesAnAccessTokenAndASpentOneIsRefreshedOnce() {
    Wire wire = new Wire();
    // First API call is refused, the retry succeeds.
    wire.apistatus = new ArrayList<>(List.of(401, 200));
    ProjectNameSDK client = liveClient(wire, exchangeOpts());

    Map<String, Object> res = client.direct(map("path", "/thing"));

    assertEquals(2, wire.token().size(),
        "expected the first refresh plus exactly one more");
    assertTrue(wire.token().get(0).body.contains("REFRESH01"),
        "the refresh token is sent in the request body, got: " + wire.token().get(0).body);
    assertTrue(wire.token().get(0).body.startsWith("{"),
        "the token request body must be JSON, got: " + wire.token().get(0).body);
    assertEquals("manual", wire.token().get(0).redirect,
        "the exchange must ask its transport to follow no redirect");

    assertEquals(2, wire.api().size(), "expected the request to be retried exactly once");
    credentialIs(wire.api().get(0).auth, "ACCESS01");
    // The retry must carry the NEW token, not the spent one.
    credentialIs(wire.api().get(1).auth, "ACCESS02");

    assertTrue(Boolean.TRUE.equals(res.get("ok")),
        "the caller sees the successful retry: " + res.get("err"));
  }

  private record Sent(ProjectNameSDK client, Wire wire, List<String> bodies, Object status,
      SdkError err) {}

  // A PUT with the keys given, refused once.
  private static Sent sentAgain(Map<String, Object> given) {
    Wire wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401, 200));
    List<String> bodies = new ArrayList<>();
    BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
      if (!url.endsWith("/" + wire.tokenpath)) {
        Object body = fetchdef.containsKey("body") ? fetchdef.get("body") : "none";
        try {
          bodies.add(body instanceof InputStream
              ? new String(((InputStream) body).readAllBytes(), StandardCharsets.UTF_8)
              : String.valueOf(body));
        }
        catch (IOException err) {
          throw new UncheckedIOException(err);
        }
      }
      return wire.apply(url, fetchdef);
    };
    Map<String, Object> opts = exchangeOpts();
    opts.put("system", map("fetch", fetch));
    ProjectNameSDK client = liveClient(wire, opts);
    Utility utility = client.getUtility();
    Context ctx = utility.makeContext.apply(map("opname", "direct"), client.getRootCtx());
    Map<String, Object> fetchdef = client.prepare(map("path", "/thing"));
    fetchdef.remove("body");
    fetchdef.put("method", "PUT");
    fetchdef.putAll(given);
    try {
      Object res = utility.fetcher.fetch(ctx, (String) fetchdef.get("url"), fetchdef);
      return new Sent(client, wire, bodies, ((Map<String, Object>) res).get("status"), null);
    }
    catch (SdkError err) {
      return new Sent(client, wire, bodies, null, err);
    }
  }

  // A body that is read once goes out again only from a fresh copy; the calls
  // after it carry the renewed token either way.
  @Test
  public void exchange_aRefusedStreamGoesOutAgainFromAFreshCopyOrNotAtAll() {
    Supplier<Object> stream =
        () -> new ByteArrayInputStream("FILE".getBytes(StandardCharsets.UTF_8));

    Sent whole = sentAgain(map("body", stream.get(), "reopen", stream));
    assertEquals(List.of(200, List.of("FILE", "FILE"), 2),
        List.of(whole.status, whole.bodies, whole.wire.token().size()));
    credentialIs(whole.wire.api().get(1).auth, "ACCESS02");

    Sent once = sentAgain(map("body", stream.get()));
    assertEquals(List.of("binary_source_spent", List.of("FILE"), 2),
        List.of(once.err.code, once.bodies, once.wire.token().size()));
    assertTrue(once.err.getMessage().contains("(status 401)"), once.err.getMessage());
    once.client.direct(map("path", "/thing"));
    assertEquals(2, once.wire.token().size());
    credentialIs(once.wire.api().get(1).auth, "ACCESS02");

    Sent none = sentAgain(map());
    assertEquals(List.of(200, List.of("none", "none")), List.of(none.status, none.bodies));
  }

  @Test
  public void exchange_aTokenRefreshedOnARefusalIsPlacedAsPrepareAuthPlacesIt() {
    Wire wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401, 200));
    Map<String, Object> opts = exchangeOpts();
    opts.putAll(cred(null, "PASS01"));
    ProjectNameSDK client = liveClient(wire, opts);

    client.direct(map("path", "/thing"));

    assertEquals(2, wire.api().size(), "expected the request to be retried exactly once");
    credentialIs(wire.api().get(0).auth, "ACCESS01", "PASS01");
    credentialIs(wire.api().get(1).auth, "ACCESS02", "PASS01");
  }

  // Whichever scheme the client chose, the re-placed token is what
  // prepareAuth places with it as the credential.
  @Test
  public void exchange_aTokenRefreshedOnARefusalIsRePlacedAsPrepareAuthPlacesItForTheSameOptions() {
    Object listed = Config.sharedConfig().get("schemes");
    List<Map<String, Object>> schemes = new ArrayList<>();
    if (listed instanceof List) {
      for (Object one : (List<Object>) listed) {
        if (one instanceof Map) {
          schemes.add((Map<String, Object>) one);
        }
      }
    }
    List<Map<String, Object>> auths = new ArrayList<>();
    auths.add(map());
    for (Map<String, Object> s : schemes) {
      if (s.get("name") instanceof String && !"".equals(s.get("name")) && !s.equals(SCHEME)
          && List.of("apikey", "bearer", "basic").contains(s.get("kind"))
          && placement(s).equals(placement(schemes.get(0)))) {
        auths.add(map("scheme", s.get("name")));
      }
    }
    for (Map<String, Object> auth : auths) {
      Map<String, Object> chosen = SCHEME;
      for (Map<String, Object> s : schemes) {
        if (null != auth.get("scheme") && auth.get("scheme").equals(s.get("name"))) {
          chosen = s;
        }
      }
      Wire wire = new Wire();
      wire.apistatus = new ArrayList<>(List.of(401, 200));
      Map<String, Object> opts = exchangeOpts();
      opts.putAll(RunnerSupport.schemeCredential(chosen, null, "PASS01"));
      opts.put("auth", auth);
      liveClient(wire, opts).direct(map("path", "/thing"));

      Map<String, Object> fetchdef = keyedTest(with(
          RunnerSupport.schemeCredential(chosen, "ACCESS02", "PASS01"), map("auth", auth)))
          .prepare(map("path", "/"));

      assertEquals(2, wire.api().size(), "expected the request to be retried");
      Call retried = wire.api().get(1);
      assertEquals(credentialOf(fetchdef), retried.has ? retried.auth : null,
          "auth " + auth + ": the re-placed token differs from prepareAuth's");
    }
    System.out.println("secrets: re-placed " + auths.size() + " refreshed token(s) in the " + CREDIN
        + " as prepareAuth places one");
  }

  // The refresh grant renews a token past its expires_in before it is sent,
  // as the client grant does, and keeps one still in its life.
  @Test
  public void exchange_aTokenPastItsExpiresInIsRenewedBeforeItIsSent() throws Exception {
    Wire wire = new Wire();
    wire.expires = 3600;
    ProjectNameSDK client = liveClient(wire, exchangeOpts());
    client.direct(map("path", "/one"));
    client.direct(map("path", "/two"));
    assertEquals(1, wire.token().size(), "a token still in its life was refreshed");

    wire = new Wire();
    wire.expires = 1;
    client = liveClient(wire, exchangeOpts());
    client.direct(map("path", "/one"));
    int before = wire.token().size();
    Thread.sleep(1100);
    client.direct(map("path", "/two"));
    int renewed = wire.token().size() - before;
    assertTrue(renewed > 0, "an expired token went out instead of a new one");
    for (Call call : wire.token()) {
      assertTrue(call.body.contains("REFRESH01"), "the renewal sends the refresh token: " + call.body);
    }
    assertEquals(2, wire.api().size(), "the renewal waited for a refusal");
    credentialIs(wire.api().get(1).auth, "ACCESS0" + wire.token().size());
    System.out.println("secrets: refresh grant renewed " + renewed + " token(s) on expiry");
  }

  // An answer of the token endpoint's holding these fields too.
  static Object answering(Object res, Map<String, Object> more) {
    Map<String, Object> body = ((Supplier<Map<String, Object>>) ((Map<String, Object>) res).get("json")).get();
    return Wire.response(200, with(body, more));
  }

  // An endpoint that takes each refresh token once, and answers with the next.
  static final class Rotating implements BiFunction<String, Map<String, Object>, Object> {
    final Wire wire = new Wire();
    final List<String> sent = new ArrayList<>();
    String takes = "REFRESH01";

    Rotating() {
      wire.apistatus = List.of(401, 200, 401, 200, 401, 200);
    }

    @Override
    public Object apply(String url, Map<String, Object> fetchdef) {
      Object res = wire.apply(url, fetchdef);
      if (!url.endsWith("/auth/token")) {
        return res;
      }
      Object token = ((Map<String, Object>) Json.parse((String) fetchdef.get("body"))).get("refresh_token");
      sent.add((String) token);
      if (!takes.equals(token)) {
        return Wire.response(401, map());
      }
      takes = "ROTATED0" + sent.size();
      return answering(res, map("refresh_token", takes));
    }
  }

  @Test
  public void exchange_aNewRefreshTokenAnAnswerGivesIsTheOneSentNextUntilTheStoreChangesItsOwn() {
    int held = 0;
    int uncached = 0;
    int changed = 0;
    int kept = 0;

    for (boolean cache : new boolean[] {true, false}) {
      String[] store = {"REFRESH01"};
      Rotating endpoint = new Rotating();
      ProjectNameSDK client = liveClient(endpoint.wire, with(secretsOpts(
          List.of(new TestProvider((name) -> "refresh_token".equals(name) ? store[0] : null)),
          "name", "refresh_token", "cache", cache, "exchange", map("active", true)),
          map("system", map("fetch", endpoint))));

      for (String path : List.of("/one", "/two")) {
        assertEquals(true, client.direct(map("path", path)).get("ok"),
            path + ", cache " + cache + ": sent " + endpoint.sent);
      }
      assertEquals(List.of("REFRESH01", "ROTATED01", "ROTATED02"), endpoint.sent, "cache " + cache);
      if (cache) {
        held += 2;
      }
      else {
        uncached += 2;
      }

      Object said = client.getUtility().clean.apply(client.getRootCtx(), "sent ROTATED01, then ROTATED02");
      assertFalse(String.valueOf(said).contains("ROTATED0"),
          "the clean registry lacks a new refresh token: " + said);

      if (!cache) {
        endpoint.takes = store[0] = "REFRESH02";
        assertEquals(true, client.direct(map("path", "/three")).get("ok"),
            "a changed store: sent " + endpoint.sent);
        assertEquals("REFRESH02", endpoint.sent.get(3));
        changed++;
      }
    }

    // What each kind of request sends next, by what the answer holds.
    Object[][] kinds = {
      {"refresh", map("refresh", "NEXT01"), "NEXT01"},
      {"refreshToken", map("refreshToken", "NEXT01", "refresh_token", "OTHER01"), "NEXT01"},
      {"refreshToken", map("refresh_token", "NEXT01"), "NEXT01"},
      {"refresh_token", map("refresh_token", ""), "REFRESH01"},
      {"api_key", map("api_key", "OTHER01", "refresh_token", "OTHER01"), "REFRESH01"},
    };
    for (Object[] kind : kinds) {
      String request = (String) kind[0];
      Wire wire = new Wire();
      wire.apistatus = List.of(401, 200);
      BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
        Object res = wire.apply(url, fetchdef);
        return url.endsWith("/auth/token") ? answering(res, (Map<String, Object>) kind[1]) : res;
      };
      liveClient(wire, with(exchangeOpts("request", request), map("system", map("fetch", fetch))))
          .direct(map("path", "/thing"));
      assertEquals(List.of(map(request, "REFRESH01"), map(request, kind[2])),
          wire.token().stream().map((call) -> Json.parse(call.body)).toList(),
          request + " answered " + kind[1]);
      kept += "REFRESH01".equals(kind[2]) ? 1 : 0;
    }

    System.out.println("secrets: rotated refresh tokens: sent next " + held + " of 2, with cache off "
        + uncached + " of 2, a changed store's " + changed + " of 1, another kind's kept " + kept
        + " of 2");
  }

  // exchange.url is the token endpoint and path is not read, and a client
  // cannot be built with a url that is not absolute http(s).
  @Test
  public void exchange_theUrlIsTheTokenEndpointAndOneNotAbsoluteHttpIsRefused() {
    String url = "https://auth.example.com/auth/token";
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, exchangeOpts("url", url, "path", "not/here"));
    client.direct(map("path", "/thing"));

    assertEquals(1, wire.token().size(), "expected one refresh");
    assertEquals(url, wire.token().get(0).url, "the refresh did not go to exchange.url");
    assertEquals(1, wire.api().size(), "expected one API call");
    assertTrue(wire.api().get(0).url.startsWith(BASE + "/"),
        "the API left the base: " + wire.api().get(0).url);
    credentialIs(wire.api().get(0).auth, "ACCESS01");

    int refused = 0;
    for (String bad : List.of("auth/token", "/auth/token", "ftp://auth.example.com/token",
        "https://", "auth.example.com/token", "http://?x")) {
      String message = "";
      try {
        liveClient(new Wire(), exchangeOpts("url", bad));
      }
      catch (RuntimeException err) {
        message = String.valueOf(err.getMessage());
      }
      assertTrue(message.contains("feature.secrets") && message.contains("url:" + bad),
          "exchange.url " + bad + " was not refused at construction: " + message);
      refused++;
    }
    System.out.println("secrets: exchange.url refreshed " + wire.token().size()
        + " token(s) at its endpoint, and construction refused " + refused + " url(s)");
  }

  @Test
  public void exchange_reachesTheRawPathsAndOneRefreshServesMany() {
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, exchangeOpts());

    client.direct(map("path", "/one"));
    client.graphql("{ two }", null, null);

    assertEquals(1, wire.token().size(), "a token still working must not be refreshed");
    assertEquals(2, wire.api().size());
    credentialIs(wire.api().get(0).auth, "ACCESS01");
    credentialIs(wire.api().get(1).auth, "ACCESS01");
  }

  @Test
  public void exchange_anExplicitRefreshWinsOverTheChain() {
    Wire wire = new Wire();
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    Map<String, Object> opts = exchangeOpts("url", BASE + "/auth/token");
    opts.put("refresh", "EXPLICIT01");
    ProjectNameSDK client = liveClient(wire, opts);

    client.direct(map("path", "/thing"));

    assertTrue(wire.token().get(0).body.contains("EXPLICIT01"),
        "the explicit refresh must win: " + wire.token().get(0).body);
  }

  // The chain is empty AND no explicit refresh: an error, never an
  // unauthenticated call.
  @Test
  public void exchange_noRefreshAnywhereIsAnErrorNotAnUnauthenticatedCall() {
    Wire wire = new Wire();
    ProjectNameSDK client = liveClient(wire, secretsOpts(
        List.of(memoryStore("envlike", "NOTHING", "x")),
        "name", "refresh_token",
        "exchange", map("active", true)));

    Map<String, Object> res = client.direct(map("path", "/thing"));

    assertFalse(Boolean.TRUE.equals(res.get("ok")), "expected a failure");
    assertEquals(0, wire.api().size(),
        "a request must not go out unauthenticated because the chain was empty:"
        + " " + wire.leak());
  }

  @Test
  public void exchange_authSwitchedOffSuppressesTheCredentialRefusalOrNot() {
    Wire wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401));
    Map<String, Object> opts = exchangeOpts();
    opts.put("auth", map("active", false));
    ProjectNameSDK client = liveClient(wire, opts);

    client.direct(map("path", "/thing"));

    assertEquals(1, wire.api().size(), "a suppressed request must not be retried");
    assertFalse(wire.api().get(0).has,
        "no credential may be sent when auth is suppressed, got \""
        + wire.api().get(0).auth + "\"");

    // AND NO REFRESH. resolve() runs before withrefresh's suppression
    // check, so the refresh token used to go to the token endpoint in a
    // request body even here. Stopping the retry does not unsend it, and
    // only the token endpoint can see this.
    assertEquals(0, wire.token().size(),
        "auth off suppressed the credential but the refresh token was still"
        + " POSTed to the exchange endpoint");
  }

  @Test
  public void exchange_testModeRefreshesNothingAndNeedsNoTokenEndpoint() {
    Wire wire = new Wire();
    Map<String, Object> opts = exchangeOpts();
    opts.put("base", BASE);
    opts.put("system", map("fetch", wire));
    ProjectNameSDK client = withSecrets(opts, (o) -> ProjectNameSDK.testSDK(null, o));

    driveEntityOpUntil(client, "resolved the fake token",
        () -> !"".equals(requireFeature(client).credential()));

    assertEquals(0, wire.calls.size(), "test mode must not do IO");
    // A deterministic placeholder, so offline suites need no configuration.
    assertEquals("test-access_token", requireFeature(client).credential());
  }

  // A bare request to another origin carries nothing the feature resolves or
  // refreshes, and a refusal from there refreshes nothing.
  @Test
  public void exchange_aRefusalFromAnotherOriginRefreshesNoTokenAndCarriesNone() {
    Wire wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(403, 200, 403));
    ProjectNameSDK client = liveClient(wire, exchangeOpts("statuses", List.of(401, 403)));

    client.direct(map("path", "/thing"));
    assertEquals(2, wire.token().size(), "the API's own refusal refreshes a token");
    credentialIs(wire.api().get(1).auth, "ACCESS02");

    Context ctx = client.getUtility().makeContext.apply(map("opname", "load"),
        client.getRootCtx());
    Object res = Fetcher.bareRequest(ctx, "http://elsewhere.test/denied",
        map("headers", map("Range", "bytes=0-9")));

    assertEquals(403, ((Map<String, Object>) res).get("status"));
    assertEquals(2, wire.token().size(), "another origin's refusal refreshed a token");
    assertEquals(3, wire.api().size(), "another origin's refusal was sent again");
    Call bare = wire.api().get(2);
    assertFalse(bare.has, "a credential went to another origin: " + wire.leak());
    assertEquals("bytes=0-9", bare.values, "another origin was sent more than was stated");
    for (String secret : List.of("REFRESH01", "ACCESS01", "ACCESS02")) {
      assertFalse(bare.url.contains(secret), secret + " went to another origin");
    }
  }

  // Two real listeners and the feature's own HTTP client: a stub follows
  // nothing. The origin answers the exchange as `answer` says and records
  // what else it gets.
  private static final class Origins {
    final List<String> elsewhere = Collections.synchronizedList(new ArrayList<>());
    final List<String> followed = Collections.synchronizedList(new ArrayList<>());
    final java.util.concurrent.atomic.AtomicInteger exchanged =
        new java.util.concurrent.atomic.AtomicInteger();
    volatile Object[] answer = new Object[] {307, ""};
    String origin;
    String base;
    String away;
  }

  private interface OriginsRun {
    void run(Origins o) throws Exception;
  }

  private static void withOrigins(OriginsRun run) throws Exception {
    Origins o = new Origins();

    com.sun.net.httpserver.HttpServer other = com.sun.net.httpserver.HttpServer.create(
        new java.net.InetSocketAddress("127.0.0.1", 0), 0);
    other.createContext("/", (ex) -> {
      String body = new String(ex.getRequestBody().readAllBytes(),
          java.nio.charset.StandardCharsets.UTF_8);
      o.elsewhere.add(ex.getRequestMethod() + " " + ex.getRequestURI().getRawPath() + " " + body);
      byte[] out = "{\"access_token\":\"ELSEWHERE01\"}".getBytes();
      ex.getResponseHeaders().set("Content-Type", "application/json");
      ex.sendResponseHeaders(200, out.length);
      ex.getResponseBody().write(out);
      ex.close();
    });
    com.sun.net.httpserver.HttpServer origin = com.sun.net.httpserver.HttpServer.create(
        new java.net.InetSocketAddress("127.0.0.1", 0), 0);
    origin.createContext("/", (ex) -> {
      String body = new String(ex.getRequestBody().readAllBytes(),
          java.nio.charset.StandardCharsets.UTF_8);
      String query = ex.getRequestURI().getRawQuery();
      String path = ex.getRequestURI().getRawPath() + (query == null ? "" : "?" + query);
      if ("/api/auth/token".equals(path)) {
        o.exchanged.incrementAndGet();
        Object[] answer = o.answer;
        ex.getResponseHeaders().set("Location", (String) answer[1]);
        ex.sendResponseHeaders((int) answer[0], -1);
        ex.close();
        return;
      }
      o.followed.add((ex.getRequestMethod() + " " + path + " " + body).trim());
      byte[] out = "{\"access_token\":\"MOVED01\"}".getBytes();
      ex.getResponseHeaders().set("Content-Type", "application/json");
      ex.sendResponseHeaders(200, out.length);
      ex.getResponseBody().write(out);
      ex.close();
    });
    other.start();
    origin.start();

    o.origin = "http://127.0.0.1:" + origin.getAddress().getPort();
    o.base = o.origin + "/api";
    o.away = "http://127.0.0.1:" + other.getAddress().getPort() + "/api/auth/token";

    try {
      run.run(o);
    }
    finally {
      origin.stop(0);
      other.stop(0);
    }
  }

  private static ProjectNameSDK redirectClient(Origins o, Map<String, Object> exchange) {
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    Map<String, Object> x = map("active", true, "url", o.base + "/auth/token");
    if (exchange != null) {
      x.putAll(exchange);
    }
    Map<String, Object> opts = map(
        "base", o.base,
        "refresh", "REFRESH01",
        "allow", allow(),
        "feature", map("secrets", map(
            "active", true,
            "name", "refresh_token",
            "exchange", x)));
    return withSecrets(opts, ProjectNameSDK::new);
  }

  // The error message of a direct call, or the result when there is none.
  private static String directMessage(Map<String, Object>[] out, ProjectNameSDK client) {
    try {
      Map<String, Object> res = client.direct(map("path", "/thing"));
      out[0] = res;
      Object err = res == null ? null : res.get("err");
      return String.valueOf(err instanceof Throwable ? ((Throwable) err).getMessage() : res);
    }
    catch (RuntimeException e) {
      return String.valueOf(e.getMessage());
    }
  }

  @Test
  public void exchange_aRedirectAnsweringTheExchangeIsAFailureAndNothingFollowsIt() throws Exception {
    withOrigins((o) -> {
      Object[][] answers = {{307, o.away}, {308, o.away}, {302, o.away}, {307, "/api/moved/token"}};
      List<String> allowed = new ArrayList<>();
      int refused = 0;

      for (Object[] a : answers) {
        o.answer = a;
        String message = directMessage(new Map[1], redirectClient(o, null));

        if (message.contains("token exchange failed: " + a[0] + " from " + o.base + "/auth/token")) {
          refused++;
        }
        else {
          allowed.add(a[0] + " to " + a[1] + ": " + message);
        }
      }

      System.out.println("secrets: exchange refused " + refused + " redirect(s), "
          + (o.elsewhere.size() + o.followed.size()) + " followed");

      assertEquals(List.of(), o.elsewhere, "the exchange reached another origin");
      assertEquals(List.of(), o.followed, "a request followed a refused exchange");
      assertEquals(List.of(), allowed, "a redirect was not a failed exchange");
      assertEquals(answers.length, refused);
    });
  }

  @Test
  public void exchange_withTheOptionARedirectOnTheExchangesOwnOriginIsFollowedAndNoOther() throws Exception {
    withOrigins((o) -> {
      String sent = " {\"refresh_token\":\"REFRESH01\"}";
      // Each case: the status, the Location, and the path the exchange is
      // asked again at, or null where the redirect is refused.
      Object[][] cases = {
        {307, "/api/moved/token", "/api/moved/token"},
        {308, o.origin + "/api/moved/token", "/api/moved/token"},
        // A Location of a query alone keeps the path that answered.
        {307, "?step=2", "/api/auth/token?step=2"},
        {307, o.away, null},
        {302, "/api/moved/token", null},
        {307, "/api/auth/token", null},
      };

      List<String> wrong = new ArrayList<>();
      int followed = 0;
      int refused = 0;
      int looped = 0;

      for (Object[] c : cases) {
        o.answer = new Object[] {c[0], c[1]};
        o.followed.clear();
        o.exchanged.set(0);

        Map<String, Object>[] out = new Map[1];
        String message = directMessage(out,
            redirectClient(o, map("redirect", "same-origin")));
        String seen = c[0] + " to " + c[1] + ": " + message + " " + o.followed;

        if (c[2] != null) {
          if (out[0] != null && Boolean.TRUE.equals(out[0].get("ok"))
              && 2 == o.followed.size() && ("POST " + c[2] + sent).equals(o.followed.get(0))) {
            followed++;
          }
          else {
            wrong.add(seen);
          }
        }
        else if (o.followed.isEmpty() && message.contains(
            "token exchange failed: " + c[0] + " from " + o.base + "/auth/token")) {
          refused++;
        }
        else {
          wrong.add(seen);
        }

        if ("/api/auth/token".equals(c[1])) {
          looped = o.exchanged.get();
        }
      }

      System.out.println("secrets: exchange opt-in followed " + followed
          + " redirect(s) on its own origin, refused " + refused + ", "
          + o.elsewhere.size() + " elsewhere");

      assertEquals(List.of(), o.elsewhere, "the exchange reached another origin");
      assertEquals(List.of(), wrong);
      assertEquals(3, followed);
      assertEquals(3, refused);
      // A redirect to itself stops at the hop limit.
      assertEquals(6, looped);
    });
  }

  // An answer the exchange or its retry does not hand on is let go once: a
  // refusal retried, a refresh refused, a hop followed. One read for its
  // token is not. direct() hands on no reader, so it lets go of the answer
  // the call ends with.
  @Test
  public void exchange_anAnswerTheExchangeOrItsRetryDoesNotHandOnIsLetGoOnce() {
    Wire retried = new Wire();
    retried.apistatus = new ArrayList<>(List.of(401, 200));
    Wire refused = new Wire();
    refused.apistatus = new ArrayList<>(List.of(401));
    refused.tokenok = 1;
    Wire moved = new Wire();
    BiFunction<String, Map<String, Object>, Object> movedfetch = (url, fetchdef) ->
        url.endsWith("/auth/token")
            ? map("status", 307, "statusText", "Temporary Redirect",
                "headers", map("location", "/api/moved/token"))
            : moved.apply(url.replace("/moved/token", "/auth/token"), fetchdef);

    Map<String, Object> got = map(
        "retried", heldBy(retried, exchangeOpts()),
        "refused", heldBy(refused, exchangeOpts()),
        "moved", heldBy(movedfetch, exchangeOpts("redirect", "same-origin")));
    assertEquals(map(
        "retried", List.of("200 /auth/token: 0", "401 /thing: 1", "200 /auth/token: 0",
            "200 /thing: 1"),
        "refused", List.of("200 /auth/token: 0", "401 /thing: 1", "500 /auth/token: 1"),
        "moved", List.of("307 /auth/token: 1", "200 /moved/token: 0", "200 /thing: 1")),
        got, "the answers were let go " + got + " time(s)");
  }

  // A token answer's body that is already data, counting the times it is let go.
  static final class HeldData extends LinkedHashMap<String, Object> implements java.io.Closeable {
    int released;

    @Override
    public void close() {
      released++;
    }
  }

  // An exchange answer without json() is let go once its token is taken or
  // found missing; one read by its json is not.
  @Test
  public void exchange_anAnswerItsJsonDoesNotReadIsLetGoOnceItsTokenTakenOrNot() {
    Map<String, Object> got = new LinkedHashMap<>();
    Wire data = null;
    for (String shape : List.of("a reader", "data", "read by its json")) {
      Wire wire = new Wire();
      List<Object> bodies = new ArrayList<>();
      BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
        Map<String, Object> res = (Map<String, Object>) wire.apply(url, fetchdef);
        if (url.endsWith("/auth/token")) {
          Object body = new FhLetGo();
          if ("data".equals(shape)) {
            HeldData held = new HeldData();
            held.putAll((Map<String, Object>) ((Supplier<Object>) res.get("json")).get());
            body = held;
          }
          if (!"read by its json".equals(shape)) {
            res.remove("json");
          }
          res.put("body", body);
          bodies.add(body);
        }
        return res;
      };
      withSecrets(with(map("base", BASE, "allow", map("op", List.of("direct")),
          "system", map("fetch", fetch)), exchangeOpts()), ProjectNameSDK::new)
          .direct(map("path", "/thing"));
      List<Integer> released = new ArrayList<>();
      for (Object body : bodies) {
        released.add(body instanceof HeldData ? ((HeldData) body).released
            : ((FhLetGo) body).count());
      }
      got.put(shape, released);
      if ("data".equals(shape)) {
        data = wire;
      }
    }
    credentialIs(data.api().get(0).auth, "ACCESS01");
    assertEquals(map("a reader", List.of(1), "data", List.of(1), "read by its json", List.of(0)),
        got, "the exchange answers were let go " + got + " time(s)");
  }

  // Each answer a direct call came by, with the times it was let go. It is
  // named by its path alone, since a query may carry the credential.
  static List<String> heldBy(BiFunction<String, Map<String, Object>, Object> fetch,
      Map<String, Object> secrets) {
    List<String> names = new ArrayList<>();
    List<FhLetGo> bodies = new ArrayList<>();
    BiFunction<String, Map<String, Object>, Object> counting = (url, fetchdef) -> {
      Object res = fetch.apply(url, fetchdef);
      if (res instanceof Map) {
        FhLetGo body = new FhLetGo();
        ((Map<String, Object>) res).put("body", body);
        String path = url.substring(BASE.length()).split("\\?")[0];
        names.add(((Map<String, Object>) res).get("status") + " " + path);
        bodies.add(body);
      }
      return res;
    };
    Map<String, Object> opts = map("base", BASE, "allow", map("op", List.of("direct")),
        // The project may give every client a prefix, which the paths below leave out.
        "path", map("prefix", ""), "system", map("fetch", counting));
    opts.putAll(secrets);
    withSecrets(opts, ProjectNameSDK::new).direct(map("path", "/thing"));
    List<String> out = new ArrayList<>();
    for (int i = 0; i < names.size(); i++) {
      out.add(names.get(i) + ": " + bodies.get(i).count());
    }
    return out;
  }

  // ------------------------------------------------------------------
  // The client-credentials grant: a form body, the client's own Basic
  // credentials, and the token renewed on a refusal or once its life is
  // spent.

  static final String CLIENTID = "CLIENT01";
  // Each half is form-encoded before the pair is joined: the colon, the
  // slash and the space must not reach the Basic value as they are.
  static final String CLIENTSECRET = "S3CR:ET/01 x";
  static final String GRANT = "grant_type=client_credentials";

  static String basic(String pair) {
    return Base64.getEncoder().encodeToString(pair.getBytes(StandardCharsets.UTF_8));
  }

  static Map<String, Object> grantOpts(Object... extra) {
    Map<String, Object> x = map("active", true, "grant", "client_credentials");
    for (int i = 0; i + 1 < extra.length; i += 2) {
      x.put((String) extra[i], extra[i + 1]);
    }
    // A provider object, so the options the caller set do not carry the pair.
    Provider vault = new TestProvider((name) ->
        "client.id".equals(name) ? CLIENTID : "client.secret".equals(name) ? CLIENTSECRET : null);
    return secretsOpts(List.of(vault), "exchange", x);
  }

  @Test
  public void exchange_theClientCredentialsGrant() throws Exception {
    String pair = basic("CLIENT01:S3CR%3AET%2F01+x");
    int[] seen = {0, 0, 0, 0, 0};

    // Every refresh was the grant: this form body, and the client's own
    // Basic credentials.
    BiFunction<Wire, String[], Void> granted = (wire, want) -> {
      for (Call call : wire.token()) {
        assertEquals("application/x-www-form-urlencoded", call.ctype);
        assertEquals("Basic " + want[1], call.authz);
        assertEquals(want[0], call.body);
        assertEquals("manual", call.redirect);
      }
      seen[0] += wire.token().size();
      return null;
    };

    // The grant posts a form body with Basic client authentication, and
    // the request carries the token.
    Wire wire = new Wire();
    liveClient(wire, with(grantOpts(), map("client", map("scope", "payments:read accounts"))))
        .direct(map("path", "/thing"));
    assertEquals(1, wire.token().size());
    granted.apply(wire, new String[] {GRANT + "&scope=payments%3Aread+accounts", pair});
    assertEquals(1, wire.api().size());
    credentialIs(wire.api().get(0).auth, "ACCESS01");

    // Without a scope the body is the grant alone, and a token with a life
    // serves the next request.
    wire = new Wire();
    wire.expires = 3600;
    ProjectNameSDK client = liveClient(wire, grantOpts());
    client.direct(map("path", "/one"));
    client.direct(map("path", "/two"));
    assertEquals(1, wire.token().size(), "a token still in its life was refreshed");
    granted.apply(wire, new String[] {GRANT, pair});
    credentialIs(wire.api().get(1).auth, "ACCESS01");

    // An explicit client id and secret win over the chain. The pair can meet
    // a set whose scheme declares its own exchange: the refresh goes there.
    Map<String, Object> explicit = map("client", map("id", "EXPLICITID01", "secret", "EXPLICITSECRET01"));
    Map<String, Object> exchange = null;
    for (Map<String, Object> scheme : Option.setSchemes(
        RunnerSupport.setOf(RunnerSupport.atPath(with(explicit, map("base", BASE)))))) {
      if (null == exchange && null != scheme.get("exchange")) {
        exchange = Helpers.toMapAny(scheme.get("exchange"));
      }
    }
    wire = new Wire();
    wire.tokenpath = tokenPath(exchange);
    client = liveClient(wire, with(grantOpts(), explicit));
    Map<String, Object> answer = client.direct(map("path", "/thing"));
    assertTrue(null != answer && Boolean.TRUE.equals(answer.get("ok")),
        "direct failed: " + (null == answer ? null : errMessage(answer)));
    assertEquals(1, wire.token().size(), "expected one refresh");
    Object url = null == exchange ? null : exchange.get("url");
    if (url instanceof String && !"".equals(url)) {
      assertEquals(url, wire.token().get(0).url);
    }
    Object scope = null == exchange ? null : exchange.get("scope");
    String scoped = scope instanceof String && !"".equals(scope)
        ? "&scope=" + URLEncoder.encode((String) scope, StandardCharsets.UTF_8) : "";
    granted.apply(wire, new String[] {GRANT + scoped, basic("EXPLICITID01:EXPLICITSECRET01")});
    assertEquals("EXPLICITID01", requireFeature(client).sekreto().getfrom("options", "client.id"));

    // A 401 refreshes the token with the grant and retries the request.
    wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401, 200));
    Map<String, Object> res = liveClient(wire, grantOpts()).direct(map("path", "/thing"));
    assertEquals(2, wire.token().size(), "expected a second refresh");
    granted.apply(wire, new String[] {GRANT, pair});
    assertEquals(2, wire.api().size(), "expected the request to be retried");
    credentialIs(wire.api().get(1).auth, "ACCESS02");
    assertTrue(Boolean.TRUE.equals(res.get("ok")), "the caller sees the successful retry");
    seen[1]++;

    // A token past its expires_in is renewed before it is sent.
    wire = new Wire();
    wire.expires = 1;
    client = liveClient(wire, grantOpts());
    client.direct(map("path", "/one"));
    int before = wire.token().size();
    Thread.sleep(1100);
    client.direct(map("path", "/two"));
    assertTrue(wire.token().size() > before, "an expired token went out instead of a new one");
    granted.apply(wire, new String[] {GRANT, pair});
    assertEquals(2, wire.api().size(), "the renewal waited for a refusal");
    credentialIs(wire.api().get(1).auth, "ACCESS0" + wire.token().size());
    seen[2]++;

    // No client credentials anywhere is an error, not an unauthenticated call.
    wire = new Wire();
    res = liveClient(wire, secretsOpts(List.of(), "exchange",
        map("active", true, "grant", "client_credentials"))).direct(map("path", "/thing"));
    assertFalse(Boolean.TRUE.equals(res.get("ok")));
    assertTrue(errMessage(res).contains(
        "no client credentials: the provider chain has no 'client.id'"), errMessage(res));
    assertEquals(0, wire.calls.size(), "a request went out without the client credentials");

    // A GET-only run refuses the refresh before anything is sent. A JVM
    // cannot set its own environment, so the probe runs in a child JVM.
    // It gets this JVM's heap ceiling, which a larger test heap raises.
    String out;
    if ("TRUE".equals(System.getenv("VOXGIG_GETONLY_GUARD"))) {
      out = getOnlyGrantProbe();
    }
    else {
      ProcessBuilder pb = new ProcessBuilder(
          ProcessHandle.current().info().command().orElse("java"),
          "-Xmx" + Runtime.getRuntime().maxMemory() / 1048576 + "m", "-XX:+UseSerialGC",
          "-XX:TieredStopAtLevel=1",
          "-cp", System.getProperty("java.class.path"), SecretsFeatureTest.class.getName());
      pb.environment().put("VOXGIG_GETONLY_GUARD", "TRUE");
      pb.redirectError(ProcessBuilder.Redirect.INHERIT);
      Process proc = pb.start();
      out = new String(proc.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
      assertEquals(0, proc.waitFor(), out);
    }
    assertTrue(out.startsWith("fetch_getonly_block [GET-ONLY GUARD] blocked POST /api/auth/token"),
        out);
    seen[3]++;

    // The client credentials stay in the feature: options() and an error
    // hold none of them. Refreshed, refused, and the second refresh fails:
    // the refusal is the answer. Then the first refresh fails.
    wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401));
    wire.tokenok = 1;
    client = liveClient(wire, grantOpts());
    Map<String, Object> failed = client.direct(map("path", "/thing"));
    assertEquals(2, wire.token().size());
    assertFalse(Boolean.TRUE.equals(failed.get("ok")));

    Wire brokenwire = new Wire();
    brokenwire.tokenok = 0;
    Map<String, Object> broken = liveClient(brokenwire, grantOpts()).direct(map("path", "/thing"));
    assertFalse(Boolean.TRUE.equals(broken.get("ok")));
    assertTrue(errMessage(broken).contains("token exchange failed: 500"), errMessage(broken));

    List<String> surfaces = List.of(
        String.valueOf(client.options()),
        String.valueOf(failed),
        String.valueOf(broken),
        errMessage(broken),
        String.valueOf(client.getUtility().clean.apply(client.getRootCtx(),
            "id " + CLIENTID + ", secret " + CLIENTSECRET + ", basic " + pair)));
    List<String> leaked = new ArrayList<>();
    for (String surface : surfaces) {
      if (surface.contains(CLIENTID) || surface.contains(CLIENTSECRET) || surface.contains(pair)) {
        leaked.add(surface);
      }
    }
    seen[4] += leaked.size();
    assertEquals(List.of(), leaked, "a client credential was carried out");

    System.out.println("secrets: client credentials grant refreshed " + seen[0] + " token(s), renewed "
        + seen[1] + " on a refusal and " + seen[2] + " on expiry, refused " + seen[3]
        + " under GET-only, " + seen[4] + " leak(s)");
  }

  public static void main(String[] args) {
    System.out.print(getOnlyGrantProbe());
  }

  // Nothing listens on port 9, so a refresh the guard let through fails
  // there; and no system.fetch, as a supplied one is the caller's and is
  // not guarded.
  static String getOnlyGrantProbe() {
    Map<String, Object> opts = grantOpts();
    opts.put("base", "http://127.0.0.1:9/api");
    opts.put("allow", map("op", List.of("direct")));
    ProjectNameSDK client = withSecrets(opts, ProjectNameSDK::new);
    Object err = client.direct(map("path", "/thing")).get("err");
    if (err instanceof JAVAPACKAGE.core.SdkError) {
      JAVAPACKAGE.core.SdkError se = (JAVAPACKAGE.core.SdkError) err;
      return se.code + " " + se.msg + "\n";
    }
    return "sent " + err + "\n";
  }

  // ------------------------------------------------------------------
  // Off by the config where it declares no auth, else by the auth.active
  // option: either way the feature places no credential, refreshes no token and
  // retries nothing.

  @Test
  public void authOff_placesNoCredentialAndRefreshesNoToken() {
    Map<String, Object> options =
        RunnerSupport.atHome(Helpers.toMapAny(Config.sharedConfig().get("options")));
    boolean declared = null != options && options.containsKey("auth");
    List<String> secrets = List.of("OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01");
    java.util.function.Predicate<Call> carries = (call) -> call.has
        || secrets.stream().anyMatch((s) -> call.values.contains(s) || call.url.contains(s));
    List<Call> sent = new ArrayList<>();
    int refreshed = 0;
    int unnamed = 0;

    // An unnamed exchange names its secret as with auth on, by the scheme's
    // credential option, or not at all where the API declares no scheme.
    Object[][] scenarios = {
      {"a key the chain resolves", map(), secretsOpts(List.of(
          memoryStore("envlike", CREDENV, "OFFKEY01"))), List.of(200)},
      {"an explicit credential", RunnerSupport.credential("OFFKEY02"), secretsOpts(List.of()),
          List.of(200)},
      {"a refusal", map(), secretsOpts(List.of(
          memoryStore("envlike", "REFRESH_TOKEN", "OFFREFRESH01")),
          "name", "refresh_token", "exchange", map("active", true)), List.of(401)},
      {"an unnamed refresh exchange", map("refresh", "OFFREFRESH01"), secretsOpts(List.of(),
          "exchange", map("active", true)), List.of(401)},
      {"an unnamed client credentials exchange",
          map("client", map("id", "OFFKEY01", "secret", "OFFKEY02")), secretsOpts(List.of(),
          "exchange", map("active", true, "grant", "client_credentials")), List.of(401)},
    };

    for (Object[] scenario : scenarios) {
      String what = (String) scenario[0];
      Wire wire = new Wire();
      wire.apistatus = new ArrayList<>((List<Integer>) scenario[3]);
      Map<String, Object> opts = new LinkedHashMap<>((Map<String, Object>) scenario[1]);
      opts.putAll((Map<String, Object>) scenario[2]);
      if (declared) {
        opts.put("auth", map("active", false));
      }
      ProjectNameSDK client = liveClient(wire, opts);

      client.direct(map("path", "/thing"));

      assertEquals(1, wire.api().size(), what + ": a request was retried with auth off");
      assertEquals(0, wire.token().size(), what + ": a token was refreshed with auth off");
      assertFalse(carries.test(wire.api().get(0)),
          what + ": a credential was sent with auth off: " + wire.leak());
      assertEquals("", requireFeature(client).credential(),
          what + ": the feature resolved a credential with auth off");

      sent.addAll(wire.api());
      refreshed += wire.token().size();
      unnamed += what.startsWith("an unnamed") ? 1 : 0;
    }

    System.out.println("secrets: auth off by " + (declared ? "option" : "config") + ": "
        + sent.size() + " request(s), " + sent.stream().filter(carries).count()
        + " credential(s), " + refreshed + " token(s)");
    System.out.println("secrets: auth off with an unnamed exchange: " + unnamed + " client(s) built");
  }

  // With the feature active the auth step leaves no mark, since the
  // credential is placed later, at the transport: a refusal reads as the
  // server sent it.
  @Test
  public void active_aRefusalReadsBare() {
    java.util.regex.Pattern bare = java.util.regex.Pattern.compile("request: 401: [^:]*$");
    java.util.function.BiConsumer<Wire, Map<String, Object>> refused = (w, opts) -> {
      lasterr.set(null);
      driveEntityOp(liveClient(w, opts), w);
      RuntimeException err = lasterr.get();
      assertNotNull(err, "a 401 did not fail the operation");
      assertTrue(bare.matcher(String.valueOf(err.getMessage())).find(),
          "expected a bare message, got: " + err.getMessage());
    };
    int[] seen = new int[3];

    Wire wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401));
    refused.accept(wire, secretsOpts(List.of(memoryStore("envlike", CREDENV, "BAREKEY01"))));
    credentialIs(wire.api().get(0).auth, "BAREKEY01");
    seen[0]++;

    wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401, 401));
    refused.accept(wire, exchangeOpts());
    assertEquals(2, wire.token().size(), "expected the first refresh and one on the refusal");
    assertEquals(2, wire.api().size(), "expected the request to be retried once");
    credentialIs(wire.api().get(1).auth, "ACCESS02");
    seen[1]++;

    wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401));
    refused.accept(wire, secretsOpts(List.of(memoryStore("empty", "UNUSED", "UNUSED01"))));
    assertFalse(wire.api().get(0).has, "nothing resolved, yet a credential went out");
    seen[2]++;

    System.out.println("secrets: 401 bare with a resolved credential: " + seen[0]
        + ", after a refresh: " + seen[1] + ", with none: " + seen[2]);
  }

  // ------------------------------------------------------------------
  // Beside a credential the caller set.

  // A header name in lower case, and with its first letter upper case.
  static List<String> spellings(String name) {
    String lower = name.toLowerCase(Locale.ROOT);
    return List.of(lower, lower.substring(0, 1).toUpperCase(Locale.ROOT) + lower.substring(1));
  }

  // The values a request carries under a header name, however it is spelled.
  static List<String> valuesOf(Call call, String name) {
    return call.headers.entrySet().stream().filter((held) -> name.equalsIgnoreCase(held.getKey()))
        .map((held) -> String.valueOf(held.getValue())).toList();
  }

  static String nameOf(Map<String, Object> scheme) {
    Object name = RunnerSupport.walk(scheme, "auth.name");
    return name instanceof String text && !text.isEmpty() ? text : "Authorization";
  }

  // The options that set a value under a scheme's name for every call: a header
  // or a cookie, in each spelling of the header, or a parameter's default.
  static List<Map<String, Object>> ways(Map<String, Object> scheme, String value) {
    String name = nameOf(scheme);
    if ("query".equals(placement(scheme))) {
      return List.of(map("params", map(name, value)));
    }
    boolean cookie = "cookie".equals(placement(scheme));
    String text = cookie ? "theme=dark; " + name + "=" + value : value;
    return spellings(cookie ? "cookie" : name).stream()
        .map((header) -> map("headers", map(header, text))).toList();
  }

  // Whether a value that went out as a credential is one the cleaned copies mask.
  static boolean registered(ProjectNameSDK client, String value) {
    Object cleaned = client.getUtility().clean.apply(client.getRootCtx(), map("probe", value));
    return !String.valueOf(cleaned).contains(value);
  }

  // An operation that declares the scheme's name as an argument, which its match
  // gives or not, through the steps it takes to its response.
  static void operate(ProjectNameSDK client, Map<String, Object> scheme, Map<String, Object> match) {
    Utility utility = client.getUtility();
    Map<String, Object> args = map("params", List.of(), placement(scheme), List.of(
        map("name", nameOf(scheme), "orig", nameOf(scheme), "kind", placement(scheme))));
    Context ctx = utility.makeContext.apply(map(
        "opname", "load",
        "point", map("parts", List.of("thing"), "args", args, "params", List.of(),
            "alias", map(), "transform", map()),
        "reqmatch", match), client.getRootCtx());
    utility.makeSpec.apply(ctx);
    utility.makeRequest.apply(ctx);
  }

  static final List<String> STATES = List.of("option", "empty", "key", "token");

  static final Map<String, Object> OWNED = map("auth", map("in", CREDIN, "name", CREDNAME));

  // The options of a client: the key as its option with the feature off, or the
  // feature on with a chain that resolves nothing, the key, or a refresh token
  // that gets one.
  static Map<String, Object> chained(String state) {
    return switch (state) {
      case "option" -> with(cred("HELDKEY01", "PASS01"), map("feature", map("secrets", map("active", false))));
      case "key" -> secretsOpts(List.of(memoryStore("envlike", CREDENV, "HELDKEY01")));
      case "token" -> exchangeOpts();
      default -> secretsOpts(List.of());
    };
  }

  static Wire refusing() {
    Wire wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401));
    return wire;
  }

  @Test
  public void own_whatACallPassesItselfGoesOutAsPassedAndItsRefusalRefreshesNothing() {
    int own = 0;
    int kept = 0;
    for (String state : STATES) {
      for (Map<String, Object> way : ways(OWNED, "OWN01")) {
        Wire wire = refusing();
        ProjectNameSDK client = liveClient(wire, chained(state));
        List<Map<String, Object>> calls = "query".equals(CREDIN)
            ? List.of(map("query", map(CREDNAME, "OWN01")), map("path", "/thing?" + CREDNAME + "=OWN01"))
            : List.of(map("ctrl", way), way);
        for (Map<String, Object> call : calls) {
          client.direct(with(map("path", "/thing"), call));
        }
        // A query argument is not the call's own.
        if (!"query".equals(CREDIN)) {
          operate(client, OWNED, map(CREDNAME, "OWN01"));
        }

        assertEquals(0, wire.token().size(), state + ": a token was refreshed");
        assertEquals("query".equals(CREDIN) ? 2 : 3, wire.api().size(), state + ": a refusal was retried");
        own += wire.api().size();
        for (Call call : wire.api()) {
          assertEquals("OWN01", carried(call, OWNED), state + ": " + way + ": " + call.url + " " + call.headers);
          kept++;
        }
      }
    }
    System.out.println("secrets: the call's own " + CREDIN + " kept on " + kept + " of " + own + " request(s)");
  }

  @Test
  public void own_whatTheClientSetsGivesWayToACredentialTheClientHoldsAndToNothingElse() {
    int sent = 0;
    int replaced = 0;
    List<List<Map<String, Object>>> given = new ArrayList<>();
    for (Map<String, Object> way : ways(OWNED, "OWN01")) {
      given.add(List.of(way, map()));
    }
    // A query argument does as the client's own parameter.
    if ("query".equals(CREDIN)) {
      given.add(List.of(map(), map(CREDNAME, "OWN01")));
    }
    for (boolean on : new boolean[] {true, false}) {
      for (String state : STATES) {
        for (List<Map<String, Object>> way : given) {
          Wire wire = refusing();
          ProjectNameSDK client = liveClient(wire,
              with(way.get(0), on ? map() : map("auth", map("active", false)), chained(state)));
          operate(client, OWNED, way.get(1));

          boolean held = on && !"empty".equals(state);
          boolean refreshed = held && "token".equals(state);
          String which = (on ? "" : "auth off, ") + state + ": " + way;
          assertEquals(refreshed ? 2 : 0, wire.token().size(), which);
          assertEquals(refreshed ? 2 : 1, wire.api().size(), which);
          for (int i = 0; i < wire.api().size(); i++) {
            Call call = wire.api().get(i);
            String value = carried(call, OWNED);
            if (held) {
              credentialIs(value, refreshed ? "ACCESS0" + (1 + i) : "HELDKEY01",
                  "option".equals(state) ? "PASS01" : "");
              replaced++;
            }
            else {
              assertEquals("OWN01", value, which + ": " + call.url + " " + call.headers);
              sent++;
            }
          }
          if (!way.get(1).isEmpty()) {
            assertEquals(!held, registered(client, "OWN01"), which);
          }
        }
      }
    }
    System.out.println("secrets: the client's " + CREDIN + " sent on " + sent + " request(s), replaced on "
        + replaced);
  }

  // ------------------------------------------------------------------
  // The sets of schemes this SDK chooses between.

  static final List<Map<String, Object>> SETS = RunnerSupport.sets();

  static final class Seen {
    int records;
    int several;
    int basic;
    int signing;
    int first;
    int refresh;
    int credname;
    int given;
    int scope;
    int again;
    int beside;
    int gave;
    int alone;
  }

  static final Seen SEEN = new Seen();

  @AfterAll
  static void setsSeen() {
    System.out.println("secrets: sets asked the chain for " + SEEN.records + " record(s) of "
        + SEEN.several + " set(s) of several schemes, " + SEEN.basic + " Basic set(s) and "
        + SEEN.signing + " signing set(s), and spent the caller's token first in " + SEEN.first
        + " client set(s)");
    System.out.println("secrets: refresh sets asked the chain for the refresh token by its own id in "
        + SEEN.refresh + " set(s), and by the credential's name where that held none in "
        + SEEN.credname);
    System.out.println("secrets: " + SEEN.given + " value(s) given in code reached their own scheme, "
        + SEEN.scope + " token request(s) carried their scheme's scope, and " + SEEN.again
        + " set(s) resolved in part were asked again");
    System.out.println("secrets: the caller's credential went out beside " + SEEN.beside
        + " set(s) resolved in part, gave way to " + SEEN.gave + " other set(s), and went out for "
        + SEEN.alone + " that resolved none");
  }

  // The kinds of scheme that send a key as given, and those that refresh a token.
  static final List<String> RAWKINDS = List.of("apikey", "bearer");
  static final List<String> REFRESHING = List.of("client", "refresh");

  // Whether a set's schemes are several, and each sends a key as given.
  static boolean severalRaw(List<Map<String, Object>> schemes) {
    return 1 < schemes.size() && schemes.stream().allMatch((x) -> RAWKINDS.contains(x.get("kind")));
  }

  // Whether some of the records meet as environment names, which are then one variable.
  static boolean meetAsEnv(List<String> ids) {
    return ids.stream().map(SecretsFeatureTest::envOf).distinct().count() < ids.size();
  }

  // A field of a form-encoded body, decoded.
  static String formValue(String body, String field) {
    for (String pair : body.split("&", -1)) {
      String[] kv = pair.split("=", 2);
      if (field.equals(URLDecoder.decode(kv[0], StandardCharsets.UTF_8))) {
        return URLDecoder.decode(1 < kv.length ? kv[1] : "", StandardCharsets.UTF_8);
      }
    }
    return null;
  }

  // What a request carries under one scheme of a set, where that scheme places it.
  static String carried(Call call, Map<String, Object> scheme) {
    String where = placement(scheme);
    String name = nameOf(scheme);
    List<String> found = new ArrayList<>();
    if ("query".equals(where)) {
      int at = call.url.indexOf('?');
      for (String pair : at < 0 ? new String[0] : call.url.substring(at + 1).split("&", -1)) {
        String[] kv = pair.split("=", 2);
        if (name.equals(URLDecoder.decode(kv[0], StandardCharsets.UTF_8))) {
          found.add(URLDecoder.decode(1 < kv.length ? kv[1] : "", StandardCharsets.UTF_8));
        }
      }
    }
    else if ("cookie".equals(where)) {
      for (String piece : String.join(", ", valuesOf(call, "cookie")).split(";")) {
        String[] kv = piece.trim().split("=", 2);
        if (name.equals(kv[0])) {
          found.add(1 < kv.length ? kv[1] : "");
        }
      }
    }
    else {
      found.addAll(valuesOf(call, name));
    }
    return String.join(", ", found);
  }

  static String formed(Map<String, Object> scheme, String value) {
    Map<String, Object> auth = Helpers.toMapAny(scheme.get("auth"));
    Object in = null == auth ? null : auth.get("in");
    Object prefix = null == auth ? null : auth.get("prefix");
    boolean header = !(in instanceof String) || "".equals(in) || "header".equals(in);
    return !header || !(prefix instanceof String) || "".equals(prefix) ? value : prefix + " " + value;
  }

  // The key a store keyed like the environment holds an option's value under.
  static String envOf(String id) {
    return String.join("_", id.split("\\.", -1)).toUpperCase(Locale.ROOT);
  }

  // The feature's options, with a chain holding each value by its option's id.
  static Map<String, Object> chain(Map<String, String> values, Object... extra) {
    Map<String, Object> store = new LinkedHashMap<>();
    for (Map.Entry<String, String> entry : values.entrySet()) {
      store.put(envOf(entry.getKey()), entry.getValue());
    }
    return secretsOpts(List.of(map("kind", "memory", "name", "envlike", "values", store)), extra);
  }

  // Options holding each value at its option's path.
  static Map<String, Object> holding(String[]... entries) {
    Map<String, Object> opts = new LinkedHashMap<>();
    for (String[] entry : entries) {
      RunnerSupport.place(opts, Option.OPTION.get(entry[0]).path(), entry[1]);
    }
    return opts;
  }

  static Map<String, Object> findSet(
      java.util.function.BiPredicate<Map<String, Object>, List<Map<String, Object>>> match) {
    for (Map<String, Object> set : SETS) {
      if (match.test(set, Option.setSchemes(set))) {
        return set;
      }
    }
    return null;
  }

  static String slotOf(Map<String, Object> scheme, String slot) {
    Map<String, Object> slots = Helpers.toMapAny(scheme.get("slot"));
    Object id = null == slots ? null : slots.get(slot);
    return id instanceof String ? (String) id : "";
  }

  // A live client of a set, wired to the recording transport. The set is
  // named, so the options are not pinned to a scheme as liveClient's are.
  @SafeVarargs
  static ProjectNameSDK setClient(Wire wire, Map<String, Object> set, Map<String, Object>... more) {
    Map<String, Object> opts = map(
        "base", BASE,
        "allow", allow(),
        "system", map("fetch", wire),
        "auth", map("scheme", set.get("name")));
    for (Map<String, Object> m : more) {
      opts.putAll(m);
    }
    Map<String, Object> placed = RunnerSupport.atPath(opts);
    ProjectNameSDK client = new ProjectNameSDK(placed);
    if (featureOf(client) != null) {
      return client;
    }
    Map<String, Object> adopted = new LinkedHashMap<>(placed);
    adopted.put("extend", List.of(new SecretsFeature()));
    return RunnerSupport.extendedClient(adopted, ProjectNameSDK::new);
  }

  static void directOk(ProjectNameSDK client) {
    Map<String, Object> res = client.direct(map("path", "/thing"));
    assertTrue(null != res && Boolean.TRUE.equals(res.get("ok")),
        "direct failed: " + (null == res ? null : errMessage(res)));
  }

  // The token endpoint a scheme's declared exchange names, as the wire matches it.
  static String tokenPath(Map<String, Object> exchange) {
    Object url = null == exchange ? null : exchange.get("url");
    if (!(url instanceof String) || "".equals(url)) {
      return "auth/token";
    }
    try {
      String path = java.net.URI.create((String) url).getPath();
      return null == path ? "auth/token" : path.replaceAll("^/+", "");
    }
    catch (IllegalArgumentException e) {
      return "auth/token";
    }
  }

  @Test
  public void sets_eachRecordOfASetOfSeveralSchemesIsAskedOfTheChainByItsOwnId() {
    // Records that meet as environment names are one variable there.
    Map<String, Object> set = findSet((s, schemes) ->
        severalRaw(schemes) && !meetAsEnv(RunnerSupport.setIds(s)));
    Assumptions.assumeTrue(null != set, "no set of this SDK sends several schemes that each place a key");
    List<String> ids = RunnerSupport.setIds(set);
    Map<String, String> values = new LinkedHashMap<>();
    for (int i = 0; i < ids.size(); i++) {
      values.put(ids.get(i), "CHAINED0" + i);
    }
    Wire wire = new Wire();
    directOk(setClient(wire, set, chain(values)));
    for (Map<String, Object> scheme : Option.setSchemes(set)) {
      String id = RunnerSupport.slotIds(scheme).get(0);
      assertEquals(formed(scheme, "CHAINED0" + ids.indexOf(id)), carried(wire.api().get(0), scheme),
          String.valueOf(scheme.get("name")));
    }
    SEEN.records += ids.size();
    SEEN.several++;
  }

  @Test
  public void sets_featureSecretsNameIsRefusedWhereTheChosenSetAsksForSeveralRecords() {
    Map<String, Object> set = findSet((s, schemes) -> 1 < schemes.size());
    Assumptions.assumeTrue(null != set, "every set of this SDK holds one scheme");
    RuntimeException err = null;
    try {
      RunnerSupport.extendedClient(RunnerSupport.atPath(with(
          map("test", map("active", true), "auth", map("scheme", set.get("name"))),
          secretsOpts(List.of(), "name", "zzname"))));
    }
    catch (RuntimeException e) {
      err = e;
    }
    assertTrue(err instanceof SdkError && "secrets_name".equals(((SdkError) err).code)
        && String.valueOf(err.getMessage()).contains("'" + set.get("name") + "'"),
        "expected secrets_name naming " + set.get("name") + ", got " + err);
  }

  @Test
  public void sets_aBasicSetAsksTheChainForItsUserAndItsPasswordByTheirIds() {
    Map<String, Object> set = findSet((s, schemes) ->
        1 == schemes.size() && "basic".equals(schemes.get(0).get("kind")));
    Assumptions.assumeTrue(null != set, "no set of this SDK sends HTTP Basic alone");
    Map<String, Object> scheme = Option.setSchemes(set).get(0);
    List<String> ids = RunnerSupport.slotIds(scheme);
    Wire wire = new Wire();
    directOk(setClient(wire, set, chain(Map.of(ids.get(0), "CHAINUSER01", ids.get(1), "CHAINPASS01"))));
    assertEquals(formed(scheme, basic("CHAINUSER01:CHAINPASS01")), carried(wire.api().get(0), scheme));
    SEEN.records += 2;
    SEEN.basic++;
  }

  @Test
  public void sets_theSignerAsksTheChainForItsKeyByEachRecordsId() {
    Map<String, Object> set = findSet((s, schemes) ->
        1 == schemes.size() && "hmac".equals(schemes.get(0).get("kind")));
    Map<String, Object> features = Helpers.toMapAny(Config.sharedConfig().get("feature"));
    Assumptions.assumeTrue(null != set && null != features && null != features.get("hmac"),
        "no set of this SDK signs alone with the hmac feature generated");
    Map<String, Object> scheme = Option.setSchemes(set).get(0);
    String id = slotOf(scheme, "id");
    String secret = slotOf(scheme, "secret");
    Map<String, Object> format = Helpers.toMapAny(scheme.get("hmac"));
    Object named = null == format ? null : format.get("header");
    String header = (named instanceof String && !"".equals(named) ? (String) named : "authorization")
        .toLowerCase(Locale.ROOT);
    List<Call> signed = new ArrayList<>();
    java.util.function.Function<Map<String, Object>, String> signedBy = (opts) -> {
      Wire wire = new Wire();
      Map<String, Object> feature = map("hmac", map("active", true));
      Map<String, Object> asked = Helpers.toMapAny(opts.get("feature"));
      if (null != asked) {
        feature.putAll(asked);
      }
      if (null != features.get("test")) {
        feature.put("test", map("active", false));
      }
      setClient(wire, set, opts, map(
          "test", map("active", true),
          "base", "http://sign.test",
          "path", map("prefix", "", "suffix", ""),
          "system", map("fetch", wire, "now", 1664932648L, "nonce", "n0"),
          "feature", feature)).direct(map("path", "/thing"));
      signed.addAll(wire.api());
      if (wire.api().isEmpty()) {
        return "";
      }
      Object value = wire.api().get(0).headers.get(header);
      return value instanceof String ? (String) value : "";
    };
    String given = signedBy.apply(holding(new String[] {id, "SIGNID01"}, new String[] {secret, "SIGNSECRET01"}));
    String chained = signedBy.apply(chain(Map.of(id, "SIGNID01", secret, "SIGNSECRET01")));
    // With the exchange on, the set has no scheme to place a refreshed token:
    // it refreshes none, and its request goes out signed as before.
    Map<String, Object> exchanging = holding(new String[] {id, "SIGNID01"}, new String[] {secret, "SIGNSECRET01"});
    exchanging.put("refresh", "REFRESH01");
    exchanging.put("feature", map("secrets", map("active", true, "exchange", map("active", true))));
    String exchanged = signedBy.apply(exchanging);
    assertFalse("".equals(given), "the signer signed nothing with its key given");
    assertEquals(given, chained, "expected the chain's key to sign as the given key does");
    assertEquals(given, exchanged, "with the exchange on, the signing set did not sign as without it");
    List<String> beside = new ArrayList<>();
    for (Call call : signed) {
      call.headers.forEach((name, value) -> {
        String lower = name.toLowerCase(Locale.ROOT);
        if (!header.equals(lower) && ("authorization".equals(lower)
            || List.of("SIGNID01", "SIGNSECRET01", "ACCESS").stream().anyMatch(String.valueOf(value)::contains))) {
          beside.add(name);
        }
      });
    }
    assertEquals(3, signed.size(), "expected one request of each client");
    assertEquals(List.of(), beside, "a header beside the signature carried a credential");
    System.out.println("secrets: signed " + signed.size() + " request(s) in " + header + ", " + beside.size()
        + " credential header(s) beside it");
    SEEN.records += 2;
    SEEN.signing++;
  }

  // Where a scheme sends, and under what name, whatever a header's case.
  static String sentAt(Map<String, Object> scheme) {
    return "header".equals(placement(scheme)) ? "header " + nameOf(scheme).toLowerCase(Locale.ROOT)
        : placement(scheme) + " " + nameOf(scheme);
  }

  // As the auth step has it for the options' own credentials: what the caller
  // sets stands in for the scheme it names, and under the first set's name
  // gives way to another set the chain resolves.
  @Test
  public void sets_whatTheCallerSetsGoesOutBesideASetTheChainResolvesInPartAndNotBesideAnother() {
    List<Map<String, Object>> first = Option.setSchemes(SETS.isEmpty() ? null : SETS.get(0)).stream()
        .filter((x) -> !"hmac".equals(x.get("kind"))).toList();
    List<Map<String, Object>> several = new ArrayList<>();
    List<Map<String, Object>> others = new ArrayList<>();
    for (Map<String, Object> set : SETS) {
      List<Map<String, Object>> schemes = Option.setSchemes(set);
      if (!schemes.stream().allMatch((x) -> RAWKINDS.contains(x.get("kind")))
          || meetAsEnv(RunnerSupport.setIds(set))) {
        continue;
      }
      if (1 < schemes.size()) {
        several.add(set);
      }
      if (set != SETS.get(0) && !first.isEmpty() && schemes.stream().noneMatch(
          (x) -> first.stream().anyMatch((one) -> sentAt(one).equals(sentAt(x))))) {
        others.add(set);
      }
    }
    Assumptions.assumeFalse(several.isEmpty() && others.isEmpty(),
        "no set of this SDK leaves a name for the caller to set");

    for (Map<String, Object> set : several) {
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        List<Map<String, Object>> rest = new ArrayList<>(Option.setSchemes(set));
        rest.remove(scheme);
        List<String> ids = rest.stream().flatMap((x) -> RunnerSupport.slotIds(x).stream()).toList();
        for (Map<String, Object> way : ways(scheme, "CALLER01")) {
          Call call = calledWith(set, scheme, way, ids);
          assertEquals("CALLER01", carried(call, scheme), set.get("name") + ": " + call.url + " " + call.headers);
          for (Map<String, Object> other : rest) {
            assertEquals(formed(other, "CHAINED01"), carried(call, other), set.get("name") + ": " + way);
          }
          SEEN.beside++;
        }
      }
    }
    for (Map<String, Object> set : others) {
      for (Map<String, Object> scheme : first) {
        for (Map<String, Object> way : ways(scheme, "CALLER01")) {
          Call call = calledWith(set, scheme, way, RunnerSupport.setIds(set));
          assertEquals("", carried(call, scheme),
              set.get("name") + ": beside the set: " + call.url + " " + call.headers);
          SEEN.gave++;
          call = calledWith(set, scheme, way, List.of());
          assertEquals("CALLER01", carried(call, scheme), set.get("name") + ": " + call.url + " " + call.headers);
          SEEN.alone++;
        }
      }
    }
  }

  // The one request of a client of a set, with what the caller set and a chain
  // that holds these options.
  static Call calledWith(Map<String, Object> set, Map<String, Object> scheme, Map<String, Object> way,
      List<String> ids) {
    Map<String, String> values = new LinkedHashMap<>();
    for (String id : ids) {
      values.put(id, "CHAINED01");
    }
    Wire wire = new Wire();
    operate(setClient(wire, set, way, chain(values)), scheme, map());
    assertEquals(1, wire.api().size(), String.valueOf(set.get("name")));
    return wire.api().get(0);
  }

  @Test
  public void sets_aClientSchemeSpendsTheCallersTokenFirstThenRefreshesWithItsDeclaredExchange() {
    Map<String, Object> set = findSet((s, schemes) -> 1 == schemes.size()
        && "client".equals(schemes.get(0).get("kind")) && null != schemes.get(0).get("exchange"));
    Assumptions.assumeTrue(null != set,
        "no set of this SDK sends a client credentials scheme with a declared exchange");
    Map<String, Object> scheme = Option.setSchemes(set).get(0);
    Map<String, Object> exchange = Helpers.toMapAny(scheme.get("exchange"));
    Wire wire = new Wire();
    wire.apistatus = new ArrayList<>(List.of(401, 200));
    wire.tokenpath = tokenPath(exchange);
    directOk(setClient(wire, set,
        holding(new String[] {slotOf(scheme, "token"), "CALLER01"},
            new String[] {slotOf(scheme, "id"), "CLIENT01"},
            new String[] {slotOf(scheme, "secret"), "SECRET01"}),
        map("base", "http://grant.test/api",
            "feature", map("secrets", map("active", true, "providers", List.of(),
                "exchange", map("active", true))))));
    List<Call> api = wire.api();
    assertEquals(2, api.size(), "expected the refused request and its retry");
    assertEquals(formed(scheme, "CALLER01"), carried(api.get(0), scheme), "first");
    assertEquals(formed(scheme, "ACCESS01"), carried(api.get(1), scheme), "retry");
    List<Call> refreshed = wire.token();
    assertEquals(1, refreshed.size(), "expected one refresh, on the refusal");
    Object url = exchange.get("url");
    if (url instanceof String && !"".equals(url)) {
      assertEquals(url, refreshed.get(0).url);
    }
    assertTrue(refreshed.get(0).body.startsWith("grant_type=client_credentials"), refreshed.get(0).body);
    assertEquals("Basic " + basic("CLIENT01:SECRET01"), refreshed.get(0).authz);
    SEEN.first++;
  }

  @Test
  public void sets_aRefreshSchemeAsksTheChainForItsRefreshTokenByThatRecordsId() {
    Map<String, Object> set = findSet((s, schemes) -> 1 == schemes.size()
        && "refresh".equals(schemes.get(0).get("kind")) && null != schemes.get(0).get("exchange")
        && !"".equals(slotOf(schemes.get(0), "refresh")));
    Assumptions.assumeTrue(null != set, "no set of this SDK sends a refresh scheme with a declared exchange");
    Map<String, Object> scheme = Option.setSchemes(set).get(0);
    Map<String, Object> exchange = Helpers.toMapAny(scheme.get("exchange"));
    Object request = exchange.get("request");
    String field = request instanceof String && !"".equals(request) ? (String) request : "refresh_token";
    java.util.function.Function<Map<String, String>, Object> sent = (values) -> {
      Wire wire = new Wire();
      wire.apistatus = new ArrayList<>(List.of(401, 200));
      wire.tokenpath = tokenPath(exchange);
      directOk(setClient(wire, set, holding(new String[] {slotOf(scheme, "token"), "CALLER01"}),
          map("base", "http://grant.test/api"),
          chain(values, "exchange", map("active", true))));
      List<Call> api = wire.api();
      assertEquals(2, api.size(), "expected the refused request and its retry");
      assertEquals(formed(scheme, "CALLER01"), carried(api.get(0), scheme), "first");
      assertEquals(formed(scheme, "ACCESS01"), carried(api.get(1), scheme), "retry");
      List<Call> refreshed = wire.token();
      assertEquals(1, refreshed.size(), "expected one refresh, on the refusal");
      Map<String, Object> body = Helpers.toMapAny(JAVAPACKAGE.utility.Json.parse(refreshed.get(0).body));
      return null == body ? null : body.get(field);
    };
    String token = slotOf(scheme, "token");
    String refresh = slotOf(scheme, "refresh");
    assertEquals("CHAINREFRESH01", sent.apply(Map.of(refresh, "CHAINREFRESH01", token, "WRONGREFRESH01")),
        "expected the refresh record's token");
    SEEN.refresh++;

    // Where the chain holds it under the credential's name alone, as 5.1.0
    // asked for it, the exchange still finds it.
    assertEquals("OLDREFRESH01", sent.apply(Map.of(token, "OLDREFRESH01")),
        "expected the token under the credential's name");
    SEEN.credname++;
  }

  @Test
  public void sets_eachValueGivenInCodeReachesItsOwnSchemeWhereTwoRecordsMeetAsEnvironmentNames() {
    Map<String, Object> set = findSet((s, schemes) ->
        severalRaw(schemes) && meetAsEnv(RunnerSupport.setIds(s)));
    Assumptions.assumeTrue(null != set,
        "no set of this SDK sends two keys whose records meet as environment names");
    List<String> ids = RunnerSupport.setIds(set);
    String[][] given = new String[ids.size()][];
    for (int i = 0; i < ids.size(); i++) {
      given[i] = new String[] {ids.get(i), "GIVEN0" + i};
    }
    // The feature places what it resolved at the transport, so the request shows it.
    Wire wire = new Wire();
    directOk(setClient(wire, set, holding(given),
        map("feature", map("secrets", map("active", true, "providers", List.of())))));
    for (Map<String, Object> scheme : Option.setSchemes(set)) {
      String id = RunnerSupport.slotIds(scheme).get(0);
      assertEquals(formed(scheme, "GIVEN0" + ids.indexOf(id)), carried(wire.api().get(0), scheme),
          String.valueOf(scheme.get("name")));
    }
    SEEN.given += ids.size();
  }

  @Test
  public void sets_eachClientSchemeAsksForItsTokenWithTheScopeItsOwnExchangeDeclares() {
    List<Map<String, Object>> scoped = SETS.stream().filter((s) -> {
      List<Map<String, Object>> schemes = Option.setSchemes(s);
      Map<String, Object> exchange = 1 == schemes.size() && "client".equals(schemes.get(0).get("kind"))
          ? Helpers.toMapAny(schemes.get(0).get("exchange")) : null;
      return null != exchange && exchange.get("scope") instanceof String scope && !scope.isEmpty();
    }).toList();
    Assumptions.assumeFalse(scoped.isEmpty(),
        "no set of this SDK sends a client scheme whose exchange declares a scope");
    for (Map<String, Object> set : scoped) {
      Map<String, Object> scheme = Option.setSchemes(set).get(0);
      Map<String, Object> exchange = Helpers.toMapAny(scheme.get("exchange"));
      Wire wire = new Wire();
      wire.tokenpath = tokenPath(exchange);
      directOk(setClient(wire, set,
          holding(new String[] {slotOf(scheme, "id"), "CLIENT01"},
              new String[] {slotOf(scheme, "secret"), "SECRET01"}),
          map("base", "http://grant.test/api",
              "feature", map("secrets", map("active", true, "providers", List.of(),
                  "exchange", map("active", true))))));
      List<Call> refreshed = wire.token();
      assertEquals(1, refreshed.size(), set.get("name") + ": expected one refresh");
      assertEquals(exchange.get("scope"), formValue(refreshed.get(0).body, "scope"),
          set.get("name") + ": " + refreshed.get(0).body);
      SEEN.scope++;
    }
  }

  @Test
  public void sets_aSetTheChainResolvesInPartIsAskedAgainOnTheNextRequest() {
    List<Map<String, Object>> parted = SETS.stream().filter((s) -> {
      List<Map<String, Object>> schemes = Option.setSchemes(s);
      return 2 == schemes.size()
          && schemes.stream().anyMatch((x) -> REFRESHING.contains(x.get("kind")) && null != x.get("exchange"))
          && schemes.stream().anyMatch((x) -> RAWKINDS.contains(x.get("kind")));
    }).toList();
    Assumptions.assumeFalse(parted.isEmpty(), "no set of this SDK sends a key beside a scheme that refreshes its token");
    for (Map<String, Object> set : parted) {
      List<Map<String, Object>> schemes = Option.setSchemes(set);
      Map<String, Object> refresher = schemes.stream().filter((x) -> REFRESHING.contains(x.get("kind"))).findFirst().get();
      Map<String, Object> key = schemes.stream().filter((x) -> RAWKINDS.contains(x.get("kind"))).findFirst().get();
      Map<String, Object> given = "client".equals(refresher.get("kind"))
          ? holding(new String[] {slotOf(refresher, "id"), "CLIENT01"},
              new String[] {slotOf(refresher, "secret"), "SECRET01"})
          : holding(new String[] {slotOf(refresher, "refresh"), "REFRESH01"});
      // The process environment cannot change here, so the chain's value
      // changes in a provider of the test's own, asked by the record's id.
      Map<String, String> late = new java.util.concurrent.ConcurrentHashMap<>();
      Wire wire = new Wire();
      wire.tokenpath = tokenPath(Helpers.toMapAny(refresher.get("exchange")));
      ProjectNameSDK client = setClient(wire, set, given, map("base", "http://grant.test/api"),
          secretsOpts(List.of(new TestProvider(late::get)), "exchange", map("active", true)));

      Map<String, Object> first = client.direct(map("path", "/one"));
      late.put(RunnerSupport.slotIds(key).get(0), "LATEKEY01");
      Map<String, Object> second = client.direct(map("path", "/two"));

      assertTrue(Boolean.TRUE.equals(first.get("ok")), set.get("name") + ": " + errMessage(first));
      assertTrue(Boolean.TRUE.equals(second.get("ok")), set.get("name") + ": " + errMessage(second));
      List<Call> api = wire.api();
      assertEquals(2, api.size(), set.get("name") + ": expected two requests");
      assertEquals("", carried(api.get(0), key), String.valueOf(set.get("name")));
      assertEquals(formed(key, "LATEKEY01"), carried(api.get(1), key), set.get("name") + ": the second request");
      assertEquals(formed(refresher, "ACCESS01"), carried(api.get(1), refresher), String.valueOf(set.get("name")));
      SEEN.again++;
    }
  }
}
