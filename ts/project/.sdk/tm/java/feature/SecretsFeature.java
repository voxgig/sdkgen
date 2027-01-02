package JAVAPACKAGE.feature;

import java.net.URI;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.Locale;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.function.BiConsumer;
import java.util.function.Function;
import java.util.function.Supplier;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.MakeUrl;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.PrepareHeaders;
import JAVAPACKAGE.utility.Threads;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;
import JAVAPACKAGE.feature.secrets.plugin.Definition;
import JAVAPACKAGE.feature.secrets.sekreto.Json;
import JAVAPACKAGE.feature.secrets.sekreto.Provider;
import JAVAPACKAGE.feature.secrets.sekreto.Sekreto;

// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The java port of
// tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, java idiom,
// and structurally the go port (tm/go/feature/secrets_feature.go) because
// java's request path has go's two properties: a synchronous hook
// pipeline, and a shared options map read raw on every caller thread.
//
// The scheme's credential option keeps exactly its old meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - a store named `options`, keyed by each record's own name - so an
// explicit value always wins, by sekreto's own first-hit rule rather than by
// special-case logic.
// When the option is unset, the remaining providers (env, dotenv, a vault)
// are asked in order, and moving a credential from code to a vault becomes
// a configuration change.
//
// WHERE THE CREDENTIAL LIVES. In feature state, never in the options: they
// are fixed at construction, and java operations run on the CALLER's thread,
// so a feature that wrote the resolved value into them would race every
// concurrent operation. The credential the wire sees is identical because the
// transport wrapper places it from this value the way prepareAuth places it.
//
// WHERE RESOLUTION HAPPENS. At the TRANSPORT seam - core/Utility.java's
// mutable `fetcher` field, which this feature wraps at init exactly as
// RetryFeature does. That is the ONE place every wire path crosses:
// core/SdkClient.java's `direct` and `graphql` funnel into `rawRequest`,
// which runs NO feature hook at all, so a PreSpec-only resolution would
// send those two raw paths out unauthenticated and never notice. Resolving
// at the transport is also what makes the fail-closed gate reachable from
// them.
//
// MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
// op proceeds, unauthenticated if nothing else supplies a credential. A
// provider ERROR (unreachable vault, bad creds) must FAIL the op: a broken
// vault never degrades into an unauthenticated request. java's feature
// hooks return void and cannot fail an operation the way ts's awaited hook
// rejection can, so the transport wrapper is installed WHENEVER the
// feature is active and refuses to send while resolution stands failed.
//
// EXCHANGE: some APIs will not take a long-lived credential at all. What
// the chain resolves is then a REFRESH token, which refreshes a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when
// a response status in `exchange.statuses` (401) says it is spent the
// wrapper refreshes it and retries the same request once. Concurrent
// refreshes share the one in-flight exchange; test mode refreshes nothing and
// answers with a deterministic fake token.
@SuppressWarnings({"unchecked"})
public class SecretsFeature extends BaseFeature {

  private SdkClient client;

  // What prepareAuth was generated from: the config declares auth only
  // where it places a credential.
  private boolean declared;

  // The set's schemes; the one a refreshed or resolved token goes to, by its
  // place among them, -1 for none; whether it is the set's only scheme.
  private List<Map<String, Object>> schemes = List.of();
  private int targetat = -1;
  private boolean lone = true;
  private String tokenid;
  private Map<String, Object> slot = Map.of();

  // The chain's name for each record the set asks for, in the order asked;
  // the records a scheme sends; what the chain resolved for each, guarded by
  // `lock`.
  private final Map<String, String> names = new LinkedHashMap<>();
  private final Set<String> sends = new LinkedHashSet<>();
  private Map<String, String> held = Map.of();

  private String secretname = "";
  private String refreshname = "";
  private final String[] clientnames = {CLIENT_ID, CLIENT_SECRET};
  private boolean cache = true;
  private Sekreto sek;

  // The context init was given: the registry every resolved value is added
  // to lives on its options.
  private Context rootctx;

  // Exchange state: null config when off; the refresh token the chain gave
  // last and the one to send, which an exchange can replace, or the client
  // grant's pair, each guarded by `lock`.
  private SecretsExchange exchange;
  private String stored = "";
  private String refresh = "";
  private String clientid = "";
  private String clientsecret = "";

  // Epoch milliseconds at which a token that stated its life is refreshed
  // again; zero when it stated none. Guarded by `lock`.
  private long renewat = 0;

  // Construction failures (a bad provider spec, an unknown plugin kind)
  // are held rather than thrown: init cannot fail the client construction
  // the way ts's throwing init does, so the transport gate below refuses
  // to send instead - a misconfigured chain stays fail-closed rather than
  // silently unauthenticated.
  //
  // volatile: written on the constructing thread, read by the transport
  // wrapper on every caller thread.
  private volatile RuntimeException initerr;

  private final Object lock = new Object();
  private SecretsCall resolving;
  private SecretsRefresh refreshing;

  // How many refreshes have ended, and the last of them: a request that found
  // it needed a token before a refresh ended takes that refresh's result.
  private int refreshed;
  private SecretsRefresh last;

  // The RESOLVED credential, injected into each request at the transport
  // seam. Guarded by `lock`; see WHERE THE CREDENTIAL LIVES above.
  private String cred = "";

  public SecretsFeature() {
    super("secrets", "0.1.0", true);
  }

  // Normalised exchange config: null when off, so every later decision is
  // a null check rather than a repeated `true == ...active`.
  private static final class SecretsExchange {
    String grant;
    String path;
    String url;
    String method;
    String request;
    String response;
    String scope;
    List<Integer> statuses;
    int retries;
    String redirect;
  }

  private static final int REDIRECT_MAX = 5;

  private static final String GRANT_CLIENT = "client_credentials";

  // An env store holds these as CLIENT_ID and CLIENT_SECRET.
  private static final String CLIENT_ID = "client.id";
  private static final String CLIENT_SECRET = "client.secret";

  // One shared in-flight resolution: late arrivals await the latch and
  // read the outcome. What they wait for runs apart, as a refresh does: on a
  // worker of the common pool, another call could run on top of it, and wait.
  private static final class SecretsCall {
    final CountDownLatch done = new CountDownLatch(1);
    RuntimeException err;
  }

  // One refresh: its result, and with a token its renewal time, the refresh
  // token it sent and, where the endpoint gave one, the one to send next.
  private static final class SecretsRefresh {
    final CountDownLatch done = new CountDownLatch(1);
    String token;
    RuntimeException err;
    long renewat;
    String sent;
    String next;
  }

  // init is sync by feature contract: build the chain, never look anything
  // up here. (featureInit only calls it when the feature options say
  // active, so there is no active check to repeat.)
  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.rootctx = ctx;
    this.active = true;

    // What PrepareAuth places: the config declares auth only where it places
    // a credential, and the client's set gives each scheme's kind and
    // placement, with auth on or off. A refreshed token goes to the scheme that
    // refreshes its token, else to the set's first that sends a credential.
    this.schemes = Option.setSchemes(Option.declaredSet(ctx));
    for (int i = 0; i < this.schemes.size() && this.targetat < 0; i++) {
      this.targetat = this.name.equals(this.schemes.get(i).get("feature")) ? i : -1;
    }
    for (int i = 0; i < this.schemes.size() && this.targetat < 0; i++) {
      this.targetat = "hmac".equals(this.schemes.get(i).get("kind")) ? -1 : i;
    }
    Map<String, Object> target = target();
    this.lone = 1 == this.schemes.size();
    this.declared = Option.configOption(ctx, Option.OPTION.get("auth")) instanceof Map;
    this.tokenid = Option.slotId(target, null);
    this.slot = null != target && this.name.equals(target.get("feature"))
        && target.get("slot") instanceof Map ? (Map<String, Object>) target.get("slot") : Map.of();

    // The provider chain is asked for each credential by its option's id, or
    // for the one of a set of one scheme by the name the caller gives.
    String named = FeatureOptions.foptStr(options, "name", "");
    this.secretname = null != target && null != this.tokenid
        ? nameOf(target, this.tokenid, named) : named;
    // A refresh token is asked for by its record's id, else the credential's name.
    String refreshid = slotid("refresh");
    this.refreshname = null == refreshid ? this.secretname
        : this.lone && !named.isEmpty() ? named : refreshid;
    this.cache = FeatureOptions.foptBool(options, "cache", true);

    // A set with no scheme to place a refreshed token refreshes none.
    Map<String, Object> xopts = FeatureOptions.foptMap(options, "exchange");
    if (null != target && FeatureOptions.foptBool(xopts, "active", false)) {
      SecretsExchange x = new SecretsExchange();
      x.grant = GRANT_CLIENT.equals(FeatureOptions.foptStr(xopts, "grant", ""))
          ? GRANT_CLIENT : "refresh_token";
      x.path = FeatureOptions.foptStr(xopts, "path", "auth/token");
      x.url = FeatureOptions.foptStr(xopts, "url", "");
      x.method = FeatureOptions.foptStr(xopts, "method", "POST");
      x.request = FeatureOptions.foptStr(xopts, "request", "refresh_token");
      x.response = FeatureOptions.foptStr(xopts, "response", "access_token");
      x.scope = FeatureOptions.foptStr(xopts, "scope", "");
      x.retries = FeatureOptions.foptInt(xopts, "retries", 1);
      x.redirect = "same-origin".equals(FeatureOptions.foptStr(xopts, "redirect", "refuse"))
          ? "same-origin" : "refuse";
      x.statuses = new ArrayList<>();
      List<Object> rawstatuses = FeatureOptions.foptList(xopts, "statuses");
      if (rawstatuses != null) {
        for (Object s : rawstatuses) {
          if (s instanceof Number) {
            x.statuses.add(((Number) s).intValue());
          }
        }
      }
      if (x.statuses.isEmpty()) {
        x.statuses.add(401);
      }
      this.exchange = x;
    }

    // The explicit credentials, where set, are the first store in the chain.
    //
    // WHICH options those are depends on the exchange. Without one, each
    // record being resolved IS a credential the transport sends. With one,
    // the scheme that refreshes its token is asked for what refreshes it - a REFRESH
    // token, or the client grant's id and secret - and its token option
    // means the opposite thing: an access token the caller already holds,
    // left alone to serve as the starting access token (see hold).
    Map<String, String> values = new LinkedHashMap<>();
    BiConsumer<String, String> give = (gname, explicit) -> {
      if (null == explicit || explicit.isEmpty()) {
        return;
      }
      register(explicit);
      if (!gname.isEmpty()) {
        values.put(gname, explicit);
      }
    };
    Function<String, String> value = (id) -> {
      Object raw = null == id ? null : Option.option(ctx, Option.OPTION.get(id));
      return raw instanceof String text ? text : "";
    };

    // A scheme that refreshes its token is asked for that token alone, and with
    // the exchange on, the chain holds what refreshes it instead.
    for (int i = 0; i < this.schemes.size(); i++) {
      Map<String, Object> scheme = this.schemes.get(i);
      if (null != this.exchange && i == this.targetat) {
        continue;
      }
      List<Object> ids = new ArrayList<>();
      if (this.name.equals(scheme.get("feature"))) {
        ids.add(Option.slotId(scheme, null));
      }
      else if (scheme.get("slot") instanceof Map<?, ?> slots) {
        ids.addAll(slots.values());
      }
      for (Object raw : ids) {
        if (raw instanceof String id && !this.names.containsKey(id)) {
          this.names.put(id, nameOf(scheme, id, named));
          give.accept(nameOf(scheme, id, named), value.apply(id));
          if (id.equals(Option.slotId(scheme, null))) {
            this.sends.add(id);
          }
        }
      }
    }

    // The exchange reads the records of the scheme it refreshes for, where the
    // set has one, else the feature's own options.
    if (null != this.exchange && GRANT_CLIENT.equals(this.exchange.grant)) {
      String[][] seats = {{"id", "clientid"}, {"secret", "clientsecret"}};
      for (int i = 0; i < seats.length; i++) {
        String id = slotid(seats[i][0]);
        if (null != id) {
          this.clientnames[i] = id;
          give.accept(id, value.apply(id));
        }
        else {
          give.accept(this.clientnames[i], FeatureOptions.foptStr(xopts, seats[i][1], ""));
        }
      }
      String scopeid = slotid("scope");
      if (null != scopeid) {
        this.exchange.scope = value.apply(scopeid);
      }
    }
    else if (null != this.exchange) {
      String held = slotid("refresh");
      give.accept(this.refreshname,
          null != held ? value.apply(held) : FeatureOptions.foptStr(xopts, "refresh", ""));
    }

    List<Object> specs = new ArrayList<>();
    if (!values.isEmpty()) {
      specs.add(new Provider() {
        @Override
        public String lookup(String name) {
          return values.get(name);
        }

        @Override
        public String describe() {
          return "options";
        }
      });
    }

    List<Object> given = FeatureOptions.foptList(options, "providers");
    if (given != null) {
      // Verbatim: a spec map and a live Provider object are both what
      // sekreto's own constructor takes, and anything else it REFUSES
      // loudly - which is better than this feature dropping it in silence.
      specs.addAll(given);
    }

    // The plugin DEFINITIONS the model selected for this feature, emitted
    // by Config generically from the catalogue's active `plugin.def`
    // entries. Upstream sekreto's contract since the registry was retired:
    // a kind not passed in `plugins` is unknown to that Sekreto, so the
    // model's choice of plugin groups IS the SDK's provider vocabulary.
    List<Definition> plugs = new ArrayList<>();
    for (Object d : Config.featurePlugins(this.name)) {
      if (d instanceof Definition) {
        plugs.add((Definition) d);
      }
    }

    try {
      this.sek = new Sekreto(new Sekreto.Options()
          .providers(specs)
          .plugins(plugs)
          .cache(this.cache)
          // A vault provider's own requests meet the GET-only guard too.
          .refuse((method, url) -> Fetcher.getOnlyRefusal(url, method)));
    }
    catch (RuntimeException err) {
      // HELD, NOT RETURNED ON. The gate that reads initerr lives in the
      // transport wrapper installed below, so `return`ing here would leave
      // the wrapper uninstalled and the field unread by anything: a
      // misconfigured chain would then send an ordinary UNAUTHENTICATED
      // request, which is fail-OPEN and the exact opposite of what this
      // field exists for. Construction failure is the one path where the
      // seam matters MOST, so it is the one path that must not skip it.
      this.initerr = err;
    }

    // Wrap the transport: the fail-closed gate needs the seam whenever the
    // feature is active, and the exchange (when on) additionally needs to
    // SEE responses - a spent token is only ever discovered from one, and
    // this is the one place a response can be seen and the request tried
    // again.
    //
    // Installed unconditionally, INCLUDING after a construction failure
    // above: this wrapper is the only reader of initerr.
    final Utility.FetcherFn inner = ctx.utility.fetcher;
    ctx.utility.fetcher = (ctx2, url, fetchdef) -> transport(ctx2, url, fetchdef, inner);
  }

  /**
   * The LIVE Sekreto instance, for callers who want arbitrary secrets or
   * redaction:
   *
   * <pre>
   *   sdk.secrets().get("db.password")
   *   sdk.secrets().redact(logline)
   * </pre>
   *
   * <p>Never a clone: sekreto holds provider state (caches, vault leases)
   * that has to stay live to be worth anything.
   */
  public Sekreto sekreto() {
    return this.sek;
  }

  /**
   * The resolved credential ("" when none) - the state the transport
   * injects. Tests and callers read it here rather than from the options
   * map, which this feature never mutates.
   */
  public String credential() {
    synchronized (this.lock) {
      return this.cred;
    }
  }

  /** What the chain resolved for a record, or the token held for the record it goes to. */
  public String credential(String id) {
    if (null == id || id.equals(this.tokenid)) {
      return credential();
    }
    synchronized (this.lock) {
      String found = this.held.get(id);
      return null == found ? "" : found;
    }
  }

  // The scheme a refreshed or resolved token goes to; null in a set without one.
  private Map<String, Object> target() {
    return 0 <= this.targetat && this.targetat < this.schemes.size()
        ? this.schemes.get(this.targetat) : null;
  }

  // The record a slot of the scheme this feature refreshes for reads; null where
  // the target refreshes no token.
  private String slotid(String key) {
    return this.slot.get(key) instanceof String id ? id : null;
  }

  // The chain's name for a record: its option's id, or for the credential of a
  // set of one scheme, the name the caller gives.
  private String nameOf(Map<String, Object> scheme, String id, String named) {
    return this.lone && !named.isEmpty() && id.equals(Option.slotId(scheme, null)) ? named : id;
  }

  // transport wraps whatever transport was current at init.
  private Object transport(Context ctx, String url, Map<String, Object> fetchdef,
      Utility.FetcherFn inner) {

    // A bare request carries nothing of the client's: no credential is
    // resolved, placed or refreshed for it.
    if (null != Origin.bareOf(ctx, url, fetchdef)) {
      return inner.fetch(ctx, url, fetchdef);
    }

    // Fail-closed, at the ONE seam every wire path crosses. Entity ops,
    // direct(), graphql() and the exchange retries all come through this
    // wrapper, so resolving HERE is what gives the raw paths - which run
    // no feature hooks at all - the same credential the entity pipeline
    // gets. resolve() is shared and cached: concurrent callers join the
    // in-flight attempt, a cached success is free, and with `cache: false`
    // the chain is asked once per REQUEST, which is that option's meaning.
    // A provider ERROR refuses the request WITH THE PROVIDER'S OWN error -
    // never an unauthenticated send.
    if (this.initerr != null) {
      throw this.initerr;
    }

    // A call that passes the client's one credential itself needs nothing
    // resolved or refreshed for it.
    List<String> own = PrepareHeaders.ownNames(ctx);
    boolean owned = owns(own, target());
    if (this.lone && owned) {
      PrepareHeaders.registerQuery(this.rootctx, url, null);
      return inner.fetch(ctx, url, fetchdef);
    }
    resolve();
    renew();

    // Inject the resolved credentials into THIS request, where prepareAuth
    // placed the caller's; the chain-resolved values live in feature state
    // instead (see `cred` and `held`), so the wrapper writes them here - same
    // construction, same suppression rules - and the shared options map
    // stays untouched.
    String token = credential();
    url = place(own, url, fetchdef, token);
    PrepareHeaders.registerQuery(this.rootctx, url, null);

    // A refusal of the call's own credential is not one of an expired token.
    if (this.exchange == null || owned) {
      return inner.fetch(ctx, url, fetchdef);
    }

    return withrefresh(ctx, url, fetchdef, inner, token);
  }

  // resolve runs one resolution, shared by every concurrent caller. A
  // settled HIT is kept only when caching is on (`cache: false` means every
  // resolve asks the chain again); a FAILURE is always cleared, so a
  // transient vault outage never poisons the client permanently - the next
  // operation asks the chain again.
  //
  // A MISS is cleared too, however caching is set. That rule is sekreto's,
  // not this feature's: `A miss is never cached: the next read asks again`,
  // in sekreto's own source. Keeping a settled miss here would override
  // that from the layer above, and a secret provisioned after startup - a
  // mounted file, a policy granted a minute late - would never be picked up
  // for the life of the client. `cache` is about caching a HIT; it was
  // never a promise to keep saying no.
  private void resolve() {
    SecretsCall call;
    boolean mine = false;

    synchronized (this.lock) {
      if (this.resolving != null) {
        call = this.resolving;
      }
      else {
        call = new SecretsCall();
        this.resolving = call;
        mine = true;
      }
    }

    if (!mine) {
      awaitLatch(call.done);
      if (call.err != null) {
        throw call.err;
      }
      return;
    }

    RuntimeException err = null;
    boolean hit = false;
    try {
      hit = Threads.apart(this::resolveonce);
    }
    catch (RuntimeException e) {
      err = e;
    }
    catch (Throwable e) {
      // An Error ends the resolution too, or its waiters would wait forever.
      err = new Sekreto.SekretoError("secrets: the resolution ended without a result");
      throw e;
    }
    finally {
      synchronized (this.lock) {
        call.err = err;
        if (err != null || !this.cache || !hit) {
          this.resolving = null;
        }
      }
      call.done.countDown();
    }

    if (err != null) {
      throw err;
    }
  }

  // prepareAuth's decision: auth the config declares, not switched off by the caller.
  private boolean authon() {
    return this.declared
        && !Boolean.FALSE.equals(Option.option(this.rootctx, Option.OPTION.get("auth.active")));
  }

  // resolveonce resolves once, reporting whether a credential came out of
  // it. That boolean is the whole of what resolve() needs to tell a
  // cacheable HIT from a miss it must not keep.
  private boolean resolveonce() {
    if (this.sek == null || !authon()) {
      return false;
    }

    // A miss after a hit, with caching off, withdraws the credential. A
    // credential each scheme sends decides the hit.
    boolean hit = true;
    Map<String, String> resolved = new LinkedHashMap<>();
    for (Map.Entry<String, String> entry : this.names.entrySet()) {
      String found = secret(entry.getValue());
      resolved.put(entry.getKey(), found);
      if (this.sends.contains(entry.getKey()) && null == found) {
        hit = false;
      }
    }
    synchronized (this.lock) {
      this.held = resolved;
    }

    if (this.exchange != null && GRANT_CLIENT.equals(this.exchange.grant)) {
      String id = secret(this.clientnames[0]);
      String key = secret(this.clientnames[1]);
      synchronized (this.lock) {
        this.clientid = id == null ? "" : id;
        this.clientsecret = key == null ? "" : key;
      }
      return hold() && hit;
    }

    if (this.exchange == null) {
      synchronized (this.lock) {
        // An UNCACHED miss after an earlier hit is a revocation: the chain
        // now says no provider has the secret, so the resolved value must
        // not keep going out on the wire. (A credential OPTION is
        // never lost here - it seats FIRST in the chain, so the chain HITS
        // while one is set and this branch is unreachable.)
        String found = null == this.tokenid ? null : resolved.get(this.tokenid);
        this.cred = found == null ? "" : found;
      }
      return hit;
    }

    String found = secret(this.refreshname);
    if (null == found && !this.secretname.isEmpty() && !this.secretname.equals(this.refreshname)) {
      found = secret(this.secretname);
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later refresh. A miss is not fatal here - the credential the
    // caller set may already be a usable access token, and the API is what
    // gets to say whether it does. A chain that answers as before leaves the
    // token an exchange gave in place of this one.
    String stored = found == null ? "" : found;
    synchronized (this.lock) {
      if (!stored.equals(this.stored)) {
        this.stored = stored;
        this.refresh = stored;
      }
    }

    return hold() && hit;
  }

  // tryget: null is a MISS (the chain had nothing), an exception is an
  // ERROR and propagates to the gate above.
  private String secret(String name) {
    String found = this.sek.tryget(name);
    register(found);
    return found;
  }

  private boolean hold() {
    // A starting access token supplied as the OPTION.
    Object raw = null == this.tokenid ? null
        : Option.option(this.rootctx, Option.OPTION.get(this.tokenid));
    int seen;
    synchronized (this.lock) {
      if ("".equals(this.cred) && raw instanceof String given) {
        this.cred = given;
      }
      if (!"".equals(this.cred)) {
        // A token is held. Spend it: if it is stale the API answers with an
        // expiry status and the transport wrapper refreshes it, which is the
        // same path expiry takes anyway.
        return true;
      }
      seen = this.refreshed;
    }

    refreshNow(seen);

    return true;
  }

  // A token past the life its refresh stated is replaced before it is
  // sent. A failed refresh leaves it held for the API to judge, as a failed
  // refresh on a refusal does.
  private void renew() {
    long at;
    int seen;
    synchronized (this.lock) {
      at = this.renewat;
      seen = this.refreshed;
    }
    if (0 == at || System.currentTimeMillis() < at) {
      return;
    }
    try {
      refreshNow(seen);
    }
    catch (RuntimeException err) {
      return;
    }
  }

  // withrefresh refreshes the token and tries the request again when the API says
  // the current one is spent.
  //
  // The retry rewrites the credential where the synchronous prepareAuth
  // placed it before this request left, holding the token that just failed:
  // a header or the cookie IN PLACE on the fetchdef, or the query of the URL
  // sent again. Rebuilt the way prepareAuth builds it, from the same options
  // auth name and prefix, so the two cannot drift.
  //
  // `used` is the token the request carries, which is what tells a stale
  // refusal apart from a fresh one.
  private Object withrefresh(Context ctx, String url, Map<String, Object> fetchdef,
      Utility.FetcherFn inner, String used) {

    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if (!authon()) {
      return inner.fetch(ctx, url, fetchdef);
    }

    int max = this.exchange.retries;
    int attempt = 0;

    while (true) {
      Object res = inner.fetch(ctx, url, fetchdef);

      if (attempt >= max || !spent(res)) {
        return res;
      }

      // Another request may have refreshed a token since this one's was
      // placed: use what is current before refreshing. A second exchange for
      // a token that is already fresh is wasted, and on a provider that
      // invalidates the previous credential on issuance it breaks the first
      // request's own retry.
      String current;
      int seen;
      synchronized (this.lock) {
        current = this.cred;
        seen = this.refreshed;
      }
      String token;

      if (!"".equals(current) && !current.equals(used)) {
        token = current;
      }
      else {
        try {
          token = refreshNow(seen);
        }
        catch (RuntimeException err) {
          // The refresh failed: answer with the API's own refusal rather
          // than this one. The caller asked for data, and the refusal is
          // the more useful of the two - the exchange error is a symptom.
          return res;
        }
      }

      Fetcher.release(res);
      // The token is renewed for the calls after this one even where its stream is spent.
      Object[] body = Transfer.resendBody(fetchdef);
      if (body == null) {
        throw Transfer.bodySpent(ctx, res, null, "repeated with the new token");
      }
      if (body[0] != null) {
        fetchdef = new LinkedHashMap<>(fetchdef);
        fetchdef.put("body", body[0]);
      }
      url = reauth(url, fetchdef, token);
      used = token;

      attempt++;
    }
  }

  private boolean spent(Object res) {
    int status = FeatureOptions.fresStatus(res);
    if (0 > status) {
      return false;
    }
    for (int s : this.exchange.statuses) {
      if (s == status) {
        return true;
      }
    }
    return false;
  }

  // Writes what the chain resolved into THIS request, where prepareAuth
  // placed each scheme's credential, over what the caller set under a scheme's
  // name and beside what the call passes: `token` for the scheme it goes to,
  // each other scheme's record. The hmac feature reads a signing scheme's
  // records itself, beneath this wrapper.
  private String place(List<String> own, String url, Map<String, Object> fetchdef, String token) {
    boolean signing = Boolean.TRUE.equals(Option.featureOption(this.rootctx, "hmac", "active"));
    String[] tokens = new String[this.schemes.size()];
    List<Map<String, Object>> lacking = new ArrayList<>();
    boolean placed = false;
    for (int i = 0; i < tokens.length; i++) {
      Map<String, Object> scheme = this.schemes.get(i);
      boolean signs = "hmac".equals(scheme.get("kind"));
      tokens[i] = "";
      if ((signs && signing) || owns(own, scheme)) {
        continue;
      }
      if (i == this.targetat) {
        tokens[i] = token;
      }
      else if (!signs) {
        tokens[i] = credential(Option.slotId(scheme, null));
      }
      if (tokens[i].isEmpty()) {
        lacking.add(scheme);
      }
      else {
        placed = true;
      }
    }

    if (!placed || !authon()) {
      return url;
    }
    Object raw = fetchdef == null ? null : fetchdef.get("headers");
    Map<String, Object> headers = raw instanceof Map ? (Map<String, Object>) raw : new LinkedHashMap<>();
    for (String name : PrepareHeaders.dropCaller(this.rootctx, headers, own, lacking)) {
      url = requery(url, name, null);
    }
    for (int i = 0; i < tokens.length; i++) {
      if (!tokens[i].isEmpty()) {
        url = reauthAt(url, fetchdef, this.schemes.get(i), tokens[i]);
      }
    }
    return url;
  }

  // Whether a call passes a scheme's credential itself.
  private boolean owns(List<String> own, Map<String, Object> scheme) {
    return scheme != null && !Collections.disjoint(
        PrepareHeaders.schemeNames(this.rootctx, List.of(scheme), this.lone), own);
  }

  // Places a refreshed token where prepareAuth placed the credential the API refused.
  private String reauth(String url, Map<String, Object> fetchdef, String token) {
    return reauthAt(url, fetchdef, target(), token);
  }

  // Where prepareAuth placed a scheme's credential: a header, the query of
  // the URL sent again, or the cookie. A set of one scheme takes the
  // client's auth.name and auth.prefix options.
  private String reauthAt(String url, Map<String, Object> fetchdef, Map<String, Object> scheme,
      String token) {
    Object sauth = null == scheme ? null : scheme.get("auth");
    Map<String, Object> auth = sauth instanceof Map ? (Map<String, Object>) sauth : Map.of();
    String where = auth.get("in") instanceof String in ? in : "header";
    String name = auth.get("name") instanceof String n && !n.isEmpty() ? n : "Authorization";
    Object prefixRaw = auth.get("prefix");
    if (this.lone) {
      Object asked = Option.option(this.rootctx, Option.OPTION.get("auth.name"));
      if (asked instanceof String a && !a.isEmpty()) {
        name = a;
      }
      prefixRaw = Option.option(this.rootctx, Option.OPTION.get("auth.prefix"));
    }

    if ("query".equals(where)) {
      return requery(url, name, token);
    }

    if (fetchdef == null) {
      return url;
    }
    Object headersRaw = fetchdef.get("headers");
    if (!(headersRaw instanceof Map)) {
      return url;
    }
    Map<String, Object> headers = (Map<String, Object>) headersRaw;

    if ("cookie".equals(where)) {
      List<String> cookies = PrepareHeaders.sentCookies(headers, List.of(name));
      cookies.add(name + "=" + token);
      PrepareHeaders.setCookies(headers, cookies);
      return url;
    }

    // The header prepareAuth wrote, lower-cased.
    String header = name.toLowerCase(java.util.Locale.ROOT);
    PrepareHeaders.dropHeaders(headers, List.of(header));

    String value = null != scheme && "basic".equals(scheme.get("kind")) ? pair(scheme, token) : token;

    String prefix = prefixRaw instanceof String ? (String) prefixRaw : "";

    if ("".equals(prefix)) {
      headers.put(header, value);
    }
    else {
      headers.put(header, prefix + " " + value);
    }
    return url;
  }

  // The URL with the credential's pair in its query, as makeUrl writes one,
  // holding the token in place of the one the API refused; without a token,
  // the URL with no such pair.
  private static String requery(String url, String name, String token) {
    String key = Struct.escurl(name);
    String[] parts = MakeUrl.partUrl(url);
    int first = -1;
    List<String> kept = new ArrayList<>();
    for (String pair : parts[1].length() < 2 ? new String[0] : parts[1].substring(1).split("&", -1)) {
      if (!key.equals(pair.split("=", 2)[0])) {
        kept.add(pair);
      }
      else if (first < 0) {
        first = kept.size();
      }
    }
    if (token != null) {
      kept.add(first < 0 ? kept.size() : first, key + "=" + Struct.escurl(token));
    }
    return parts[0] + (kept.isEmpty() ? "" : "?" + String.join("&", kept)) + parts[2];
  }

  // Under Basic the token is the user half: prepareAuth's pair.
  private String pair(Map<String, Object> scheme, String token) {
    Object pass = Option.heldOption(this.rootctx, Option.slotId(scheme, "pass"));
    String pair = Base64.getEncoder().encodeToString(
        (token + ":" + (pass instanceof String ? (String) pass : ""))
            .getBytes(StandardCharsets.UTF_8));
    register(pair);
    return pair;
  }

  // refresh an access token by the exchange's grant, one refresh at a time. A
  // request that needs a token while a refresh runs takes its token or its
  // error, and so does one that found it needed a token (when `seen`
  // refreshes had ended) before a refresh ended.
  private String refreshNow(int seen) {
    // TEST MODE REFRESHES NOTHING. The test feature replaces the transport so
    // no request leaves the process; an exchange here would be the one HTTP
    // call it could not stop, and it would need a live token endpoint for a
    // suite whose whole point is not needing one. A deterministic,
    // obviously-fake token instead - the same answer makeOptions gives a
    // required server variable, for the same reason.
    if (!"live".equals(this.client.mode)) {
      String token = "test-" + this.exchange.response;
      register(token);
      synchronized (this.lock) {
        this.cred = token;
      }
      return token;
    }

    SecretsRefresh b;
    boolean mine = false;

    synchronized (this.lock) {
      if (this.refreshing != null) {
        b = this.refreshing;
      }
      else if (this.refreshed != seen) {
        b = this.last;
      }
      else {
        b = new SecretsRefresh();
        this.refreshing = b;
        mine = true;
      }
    }

    if (!mine) {
      awaitLatch(b.done);
      if (b.err != null) {
        throw b.err;
      }
      return b.token;
    }

    try {
      Threads.apart(() -> {
        refreshonce(b);
        return b;
      });
    }
    catch (RuntimeException e) {
      b.err = e;
    }
    catch (Throwable e) {
      // An Error ends the refresh too, or its waiters would wait forever.
      b.err = new Sekreto.SekretoError("secrets: the token refresh ended without a result");
      throw e;
    }
    finally {
      synchronized (this.lock) {
        this.refreshing = null;
        this.last = b;
        this.refreshed++;
        if (b.err == null) {
          this.cred = b.token;
          this.renewat = b.renewat;
          // Not in place of one the store gave since the exchange began.
          if (b.next != null && b.sent.equals(this.refresh)) {
            this.refresh = b.next;
          }
        }
      }
      b.done.countDown();
    }

    if (b.err != null) {
      throw b.err;
    }
    return b.token;
  }

  // Every value this feature resolves or refreshes is a secret the SDK handles,
  // and none arrives under an option key the intake registration saw.
  private void register(String value) {
    Context ctx = this.rootctx;
    if (value != null && ctx != null && ctx.utility != null && ctx.utility.cleanAdd != null) {
      ctx.utility.cleanAdd.apply(ctx, value);
    }
  }

  private void refreshonce(SecretsRefresh b) {
    SecretsExchange x = this.exchange;
    boolean client = GRANT_CLIENT.equals(x.grant);
    String refresh;
    String clientid;
    String clientsecret;
    synchronized (this.lock) {
      refresh = this.refresh;
      clientid = this.clientid;
      clientsecret = this.clientsecret;
    }

    // Each named by the option the caller sets it with.
    if (client) {
      String[][] held = {
        {clientid, this.clientnames[0], seatPath("id", "exchange.clientid")},
        {clientsecret, this.clientnames[1], seatPath("secret", "exchange.clientsecret")},
      };
      for (String[] h : held) {
        if ("".equals(h[0])) {
          throw new Sekreto.SekretoError(
              "secrets: no client credentials: the provider chain has no '"
              + h[1] + "', and " + h[2] + " is unset");
        }
      }
    }
    else if ("".equals(refresh)) {
      boolean both = !this.secretname.isEmpty() && !this.secretname.equals(this.refreshname);
      throw new Sekreto.SekretoError(
          "secrets: no refresh token: the provider chain has no '" + this.refreshname
          + (both ? "' or '" + this.secretname : "") + "', and "
          + seatPath("refresh", "exchange.refresh") + " is unset");
    }

    // Without exchange.url the token endpoint is RELATIVE to the base, which
    // already carries whatever account or tenant segment the server URL declares.
    Object baseRaw = Option.option(this.rootctx, Option.OPTION.get("base"));
    String base = baseRaw instanceof String ? (String) baseRaw : "";
    while (base.endsWith("/")) {
      base = base.substring(0, base.length() - 1);
    }
    String path = x.path;
    while (path.startsWith("/")) {
      path = path.substring(1);
    }
    String url = x.url.isEmpty() ? base + "/" + path : x.url;


    // The body is SERIALISED, never concatenated: a refresh token (or a
    // configured request-field name) carrying a quote, backslash or
    // newline must arrive as that literal value, not as malformed JSON.
    Map<String, Object> payload = new LinkedHashMap<>();
    payload.put(x.request, refresh);

    Map<String, Object> headers = new LinkedHashMap<>();
    if (client) {
      headers.put("content-type", "application/x-www-form-urlencoded");
      headers.put("authorization", "Basic " + clientpair(clientid, clientsecret));
    }
    else {
      headers.put("content-type", "application/json");
    }

    Map<String, Object> fetchdef = new LinkedHashMap<>();
    fetchdef.put("method", x.method);
    fetchdef.put("headers", headers);
    fetchdef.put("body", client ? grantbody() : Json.stringify(payload));
    // Never followed by the client: a redirect would carry the refresh token on.
    fetchdef.put("redirect", "manual");
    // Its own bound, in milliseconds: the timeout feature's wrapper is above it.
    fetchdef.put("timeout", 30000);

    // Not the wrapped transport, which would recurse on the first expiry.
    Object res = exchangeFetch(url, fetchdef);

    // By option alone, and only while the exchange stays on its own origin.
    String at = url;
    for (int hops = 0; "same-origin".equals(x.redirect) && hops < REDIRECT_MAX; hops++) {
      String next = moved(url, at, res);
      if (next == null) {
        break;
      }
      at = next;
      Fetcher.release(res);
      res = exchangeFetch(at, fetchdef);
    }

    int status = FeatureOptions.fresStatus(res);
    if (200 > status || 300 <= status) {
      Fetcher.release(res);
      throw new Sekreto.SekretoError(
          "secrets: token exchange failed: " + status + " from " + url);
    }

    Object body = null;
    boolean read = false;
    if (res instanceof Map) {
      Object jsonRaw = ((Map<String, Object>) res).get("json");
      read = jsonRaw instanceof Supplier;
      if (read) {
        body = ((Supplier<Object>) jsonRaw).get();
      }
      else {
        Object bodyRaw = ((Map<String, Object>) res).get("body");
        body = bodyRaw instanceof String ? Json.parse(Media.jsonText((String) bodyRaw)) : bodyRaw;
      }
    }

    String token = "";
    if (body instanceof Map) {
      Object t = ((Map<String, Object>) body).get(x.response);
      token = t instanceof String ? (String) t : "";
    }

    if (!read) {
      Fetcher.release(res);
    }

    if ("".equals(token)) {
      throw new Sekreto.SekretoError(
          "secrets: token exchange returned no '" + x.response + "' field from " + url);
    }

    register(token);
    b.token = token;
    b.renewat = expiry(((Map<String, Object>) body).get("expires_in"));

    // The endpoint may refuse the token sent from now on, or revoke both.
    b.sent = refresh;
    b.next = client ? null : reissued(x, (Map<String, Object>) body);
    register(b.next);
  }

  // The refresh token an answer gives in place of the one sent, by the name
  // that one had, else `refresh_token`. An exchange can also send a key or a
  // password, which it is asked with again whatever the answer holds.
  private static String reissued(SecretsExchange x, Map<String, Object> body) {
    if (x.request.toLowerCase(Locale.ROOT).contains("refresh")) {
      for (String name : List.of(x.request, "refresh_token")) {
        if (!name.equals(x.response) && body.get(name) instanceof String next && !next.isEmpty()) {
          return next;
        }
      }
    }
    return null;
  }

  // Where a caller sets what refreshes a token: the option a slot of the scheme
  // reads, else the feature's own.
  private String seatPath(String key, String at) {
    String id = slotid(key);
    return null != id && null != Option.OPTION.get(id) ? Option.OPTION.get(id).path()
        : Option.featurePath("secrets", at);
  }

  // RFC 6749 section 2.3.1: each half form-encoded before the pair is joined.
  private String clientpair(String clientid, String clientsecret) {
    String pair = Base64.getEncoder().encodeToString(
        (formPart(clientid) + ":" + formPart(clientsecret))
            .getBytes(StandardCharsets.UTF_8));
    register(pair);
    return pair;
  }

  private String grantbody() {
    String scope = this.exchange.scope;
    return "grant_type=" + GRANT_CLIENT + ("".equals(scope) ? "" : "&scope=" + formPart(scope));
  }

  // Renewed a minute early, as sekreto renews its own tokens, and never
  // within a second of the refresh. No expires_in sets no expiry.
  private static long expiry(Object expires) {
    double seconds = 0;
    if (expires instanceof Number) {
      seconds = ((Number) expires).doubleValue();
    }
    else if (expires instanceof String) {
      try {
        seconds = Double.parseDouble((String) expires);
      }
      catch (NumberFormatException err) {
        seconds = 0;
      }
    }
    if (!(0 < seconds)) {
      return 0;
    }
    return System.currentTimeMillis() + (long) (Math.max(seconds - 60, 1) * 1000);
  }

  // The form codec's serialisation, as URLEncoder writes it: that codec ships
  // only with a model whose points send a form body, and the grant is chosen
  // at run time.
  private static String formPart(String value) {
    return URLEncoder.encode(value, StandardCharsets.UTF_8);
  }

  // The SDK's own transport, beneath every feature's wrapper: it holds the
  // test feature's block and the GET-only guard.
  private Object exchangeFetch(String url, Map<String, Object> fetchdef) {
    return Fetcher.fetcher(this.rootctx, url, fetchdef);
  }

  // Where a 307 or 308 points, when that is on the exchange's own origin. Any
  // other redirect would drop the body or leave the origin.
  private static String moved(String url, String at, Object res) {
    int status = FeatureOptions.fresStatus(res);
    if (307 != status && 308 != status) {
      return null;
    }
    String location = FeatureOptions.fresHeader(res, "location");
    if ("".equals(location)) {
      return null;
    }
    try {
      URI next = Fetcher.resolveLocation(URI.create(at), location);
      String origin = originOf(next);
      return origin != null && origin.equals(originOf(URI.create(url))) ? next.toString() : null;
    }
    catch (RuntimeException e) {
      return null;
    }
  }

  private static String originOf(URI uri) {
    String scheme = uri.getScheme();
    String host = uri.getHost();
    if (scheme == null || host == null) {
      return null;
    }
    scheme = scheme.toLowerCase(Locale.ROOT);
    int port = uri.getPort() < 0 ? ("https".equals(scheme) ? 443 : 80) : uri.getPort();
    return scheme + "://" + host.toLowerCase(Locale.ROOT) + ":" + port;
  }

  private static void awaitLatch(CountDownLatch latch) {
    try {
      Threads.await(latch, Long.MAX_VALUE, null);
    }
    catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new Sekreto.SekretoError("secrets: interrupted while resolving");
    }
  }
}
