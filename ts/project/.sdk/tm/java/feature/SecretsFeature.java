package JAVAPACKAGE.feature;

import java.net.URI;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Locale;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.function.Supplier;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Param;
import JAVAPACKAGE.utility.struct.Struct;
import JAVAPACKAGE.feature.secrets.plugin.Definition;
import JAVAPACKAGE.feature.secrets.sekreto.Json;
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
// provider - a `memory` store named `options` - so an explicit value always
// wins, by sekreto's own first-hit rule rather than by special-case logic.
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
// the chain resolves is then a REFRESH token, which buys a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when
// a response status in `exchange.statuses` (401) says it is spent the
// wrapper buys another and retries the same request once. Concurrent
// purchases share the one in-flight exchange; test mode buys nothing and
// answers with a deterministic fake token.
@SuppressWarnings({"unchecked"})
public class SecretsFeature extends BaseFeature {

  private SdkClient client;

  // What prepareAuth was generated from: the config declares auth only
  // where it places a credential, and composes Basic where the primary or a
  // scheme the caller may choose is Basic.
  private boolean declared;
  private boolean basic;
  private String where = "header";
  private String credname = "Authorization";

  private String secretname = "";
  private boolean cache = true;
  private Sekreto sek;

  // The context init was given: the registry every resolved value is added
  // to lives on its options.
  private Context rootctx;

  // Exchange state: null config when off; the refresh credential the chain
  // resolved, or the client grant's pair; the single in-flight purchase.
  private SecretsExchange exchange;
  private String refresh = "";
  private String clientid = "";
  private String clientsecret = "";

  // Epoch milliseconds at which a token that stated its life is bought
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
  private SecretsBuy buying;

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
  // read the outcome.
  private static final class SecretsCall {
    final CountDownLatch done = new CountDownLatch(1);
    RuntimeException err;
  }

  private static final class SecretsBuy {
    final CountDownLatch done = new CountDownLatch(1);
    String token;
    RuntimeException err;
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
    // a credential, and the client's scheme gives its kind and placement.
    Map<String, Object> scheme = Option.authScheme(ctx);
    this.declared = Option.configOption(ctx, Option.OPTION.get("auth")) instanceof Map;
    this.basic = null != scheme && "basic".equals(scheme.get("kind"));
    Object sauth = null == scheme ? null : scheme.get("auth");
    Object where = sauth instanceof Map ? ((Map<?, ?>) sauth).get("in") : null;
    this.where = "query".equals(where) || "cookie".equals(where) ? (String) where : "header";
    Object credname = Option.configOption(ctx, Option.OPTION.get("auth.name"));
    this.credname = credname instanceof String && !"".equals(credname)
        ? (String) credname : "Authorization";

    // The provider chain is asked for the credential by its option's id.
    this.secretname = FeatureOptions.foptStr(options, "name", "");
    if ("".equals(this.secretname)) {
      String id = Option.slotId(scheme, null);
      this.secretname = null == id ? "" : id;
    }
    this.cache = FeatureOptions.foptBool(options, "cache", true);

    Map<String, Object> xopts = FeatureOptions.foptMap(options, "exchange");
    if (FeatureOptions.foptBool(xopts, "active", false)) {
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

    // The explicit credential, when set, is the first store in the chain.
    //
    // WHICH option that is depends on the exchange. Without one, the
    // secret being resolved IS the credential the transport sends, so the
    // scheme's credential option is it. With one, the secret is a REFRESH
    // token and that option means the opposite thing - an access token the
    // caller already holds - so the explicit seat belongs to `refresh`, and
    // the credential is left alone to serve as the starting access token (see
    // resolveonce). The client grant seats its client id and secret there instead.
    Map<String, String> seated = new LinkedHashMap<>();
    if (this.exchange == null) {
      Object raw = Option.slotOption(ctx, scheme, null);
      seated.put(this.secretname, raw instanceof String ? (String) raw : "");
    }
    else if (GRANT_CLIENT.equals(this.exchange.grant)) {
      seated.put(CLIENT_ID, FeatureOptions.foptStr(xopts, "clientid", ""));
      seated.put(CLIENT_SECRET, FeatureOptions.foptStr(xopts, "clientsecret", ""));
    }
    else {
      seated.put(this.secretname, FeatureOptions.foptStr(xopts, "refresh", ""));
    }

    List<Object> specs = new ArrayList<>();

    Map<String, Object> values = new LinkedHashMap<>();
    for (Map.Entry<String, String> entry : seated.entrySet()) {
      String explicit = entry.getValue();
      if ("".equals(explicit)) {
        continue;
      }
      register(explicit);
      try {
        values.put(Sekreto.envkey(entry.getKey(), null), explicit);
      }
      catch (RuntimeException err) {
        // A malformed secret name: the chain refuses it at lookup with the
        // same message, so seating a store keyed by nothing helps nobody.
      }
    }
    if (!values.isEmpty()) {
      Map<String, Object> spec = new LinkedHashMap<>();
      spec.put("kind", "memory");
      spec.put("name", "options");
      spec.put("values", values);
      specs.add(spec);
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

  // transport wraps whatever transport was current at init.
  private Object transport(Context ctx, String url, Map<String, Object> fetchdef,
      Utility.FetcherFn inner) {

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
    resolve();
    renew();

    // Inject the resolved credential into THIS request, where prepareAuth
    // placed the caller's credential; the chain-resolved value lives in feature
    // state instead, so the wrapper writes it here - same construction, same
    // suppression rules - and the shared options map stays untouched.
    // A call that passes its own credential header sends that, as
    // prepareAuth leaves it, and buys nothing on its refusal.
    boolean own = own(ctx);
    String token = credential();
    if (!"".equals(token) && !own) {
      url = reauth(url, fetchdef, token);
    }

    if (this.exchange == null || own) {
      return inner.fetch(ctx, url, fetchdef);
    }

    return withrefresh(ctx, url, fetchdef, inner);
  }

  // The header prepareAuth writes: auth.name, or the declared name, lower-cased.
  private String headername() {
    Object given = Option.option(this.rootctx, Option.OPTION.get("auth.name"));
    return (given instanceof String && !"".equals(given) ? (String) given : this.credname)
        .toLowerCase(Locale.ROOT);
  }

  // prepareAuth's first exit: the call passes the credential header itself,
  // under the declared or the run-time name, in any case.
  private boolean own(Context ctx) {
    if (!"header".equals(this.where) || ctx == null) {
      return false;
    }
    List<String> named = List.of(this.credname.toLowerCase(Locale.ROOT), headername());
    for (Param.CallArg arg : Param.callArgs(ctx, "header")) {
      if (arg.val() != null && named.contains(arg.wire().toLowerCase(Locale.ROOT))) {
        return true;
      }
    }
    Map<String, Object> call = null == ctx.ctrl ? null : ctx.ctrl.headers;
    if (null != call) {
      for (Map.Entry<String, Object> e : call.entrySet()) {
        if (e.getValue() != null && named.contains(String.valueOf(e.getKey()).toLowerCase(Locale.ROOT))) {
          return true;
        }
      }
    }
    return false;
  }

  // prepareAuth's other exit: a signing scheme's credential is the signature
  // the hmac feature writes on each attempt.
  private boolean signs() {
    Map<String, Object> scheme = Option.authScheme(this.rootctx);
    return null != scheme && "hmac".equals(scheme.get("kind"));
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
      hit = resolveonce();
    }
    catch (RuntimeException e) {
      err = e;
    }

    synchronized (this.lock) {
      call.err = err;
      if (err != null || !this.cache || !hit) {
        this.resolving = null;
      }
    }
    call.done.countDown();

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

    // The client-credentials grant asks the chain for the client's pair, not
    // for `name`.
    if (this.exchange != null && GRANT_CLIENT.equals(this.exchange.grant)) {
      String id = this.sek.tryget(CLIENT_ID);
      register(id);
      String secret = this.sek.tryget(CLIENT_SECRET);
      register(secret);
      this.clientid = id == null ? "" : id;
      this.clientsecret = secret == null ? "" : secret;
      return hold();
    }

    // tryget: null is a MISS (the chain had nothing), an exception is an
    // ERROR and propagates to the gate above.
    String found = this.sek.tryget(this.secretname);
    register(found);

    if (this.exchange == null) {
      synchronized (this.lock) {
        // An UNCACHED miss after an earlier hit is a revocation: the chain
        // now says no provider has the secret, so the resolved value must
        // not keep going out on the wire. (A credential OPTION is
        // never lost here - it seats FIRST in the chain as a memory
        // provider, so the chain HITS while one is set and this branch is
        // unreachable.)
        this.cred = found == null ? "" : found;
      }
      return found != null;
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later purchase. A miss is not fatal here - the credential the
    // caller set may already be a usable access token, and the API is what
    // gets to say whether it does.
    this.refresh = found == null ? "" : found;

    return hold();
  }

  private boolean hold() {
    String given = credential();
    if ("".equals(given)) {
      // A starting access token supplied as the OPTION.
      Object raw = Option.slotOption(this.rootctx, Option.authScheme(this.rootctx), null);
      given = raw instanceof String ? (String) raw : "";
      synchronized (this.lock) {
        this.cred = given;
      }
    }

    if (!"".equals(given)) {
      // A starting access token was supplied. Spend it: if it is stale the
      // API answers with an expiry status and the transport wrapper buys
      // another, which is the same path expiry takes anyway.
      return true;
    }

    buy();

    return true;
  }

  // A token past the life its purchase stated is replaced before it is
  // sent. A failed purchase leaves it held for the API to judge, as a failed
  // purchase on a refusal does.
  private void renew() {
    long at;
    synchronized (this.lock) {
      at = this.renewat;
    }
    if (0 == at || System.currentTimeMillis() < at) {
      return;
    }
    try {
      buy();
    }
    catch (RuntimeException err) {
      return;
    }
  }

  // withrefresh buys a token and tries the request again when the API says
  // the current one is spent.
  //
  // The retry rewrites the credential where the synchronous prepareAuth
  // placed it before this request left, holding the token that just failed:
  // a header or the cookie IN PLACE on the fetchdef, or the query of the URL
  // sent again. Rebuilt the way prepareAuth builds it, from the same options
  // auth name and prefix, so the two cannot drift.
  private Object withrefresh(Context ctx, String url, Map<String, Object> fetchdef,
      Utility.FetcherFn inner) {

    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if (!authon()) {
      return inner.fetch(ctx, url, fetchdef);
    }

    int max = this.exchange.retries;
    int attempt = 0;

    while (true) {
      // The credential THIS attempt goes out with, captured before it
      // leaves: it is what tells a stale refusal apart from a fresh one.
      String used = credential();

      Object res = inner.fetch(ctx, url, fetchdef);

      if (attempt >= max || !spent(res)) {
        return res;
      }

      // Another request may have bought a token while this one was in
      // flight. Concurrent expiries share the in-flight purchase, but
      // STAGGERED ones do not - so spend what is current before buying: a
      // second exchange for a token that is already fresh is wasted, and
      // on a provider that invalidates the previous credential on issuance
      // it breaks the first request's own retry.
      String current = credential();
      String token;

      if (!"".equals(current) && !current.equals(used)) {
        token = current;
      }
      else {
        try {
          token = buy();
        }
        catch (RuntimeException err) {
          // The purchase failed: answer with the API's own refusal rather
          // than this one. The caller asked for data, and the refusal is
          // the more useful of the two - the exchange error is a symptom.
          return res;
        }
      }

      url = reauth(url, fetchdef, token);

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

  // Where prepareAuth placed the credential the API refused: a header, the
  // query of the URL sent again, or the cookie.
  private String reauth(String url, Map<String, Object> fetchdef, String token) {
    if (signs()) {
      return url;
    }

    // Suppressed auth means NO credential, the same answer prepareAuth gives.
    // Reached defensively - withrefresh does not retry at all when auth is
    // null - but this is the function that writes the credential, so it is
    // where the rule has to hold.
    boolean on = authon();
    Object given = Option.option(this.rootctx, Option.OPTION.get("auth.name"));
    String name = given instanceof String && !"".equals(given) ? (String) given : this.credname;

    if ("query".equals(this.where)) {
      return requery(url, name, on ? token : null);
    }

    if (fetchdef == null) {
      return url;
    }
    Object headersRaw = fetchdef.get("headers");
    if (!(headersRaw instanceof Map)) {
      return url;
    }
    Map<String, Object> headers = (Map<String, Object>) headersRaw;

    if ("cookie".equals(this.where)) {
      recookie(headers, name, on ? token : null);
      return url;
    }

    // As prepareAuth: with auth off the headers go as they are.
    if (!on) {
      return url;
    }

    String header = headername();

    String value = this.basic ? pair(token) : token;

    Object prefixRaw = Option.option(this.rootctx, Option.OPTION.get("auth.prefix"));
    String prefix = prefixRaw instanceof String ? (String) prefixRaw : "";

    // The credential replaces a header of either name, whatever its case, as
    // prepareAuth's does.
    String declared = this.credname.toLowerCase(Locale.ROOT);
    headers.keySet().removeIf(key -> !key.equals(header)
        && (key.toLowerCase(Locale.ROOT).equals(header) || key.toLowerCase(Locale.ROOT).equals(declared)));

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
    int at = url.indexOf('?');
    int first = -1;
    List<String> kept = new ArrayList<>();
    for (String pair : at < 0 ? new String[0] : url.substring(at + 1).split("&", -1)) {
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
    String bare = at < 0 ? url : url.substring(0, at);
    return kept.isEmpty() ? bare : bare + "?" + String.join("&", kept);
  }

  // The cookie header as prepareAuth's cookie helper writes it: the other
  // cookies kept in order, the credential's replaced, and no header when
  // none is left.
  private static void recookie(Map<String, Object> headers, String name, String token) {
    Object existing = headers.get("cookie");
    List<String> kept = new ArrayList<>();
    for (String piece : existing instanceof String ? ((String) existing).split(";") : new String[0]) {
      String cookie = piece.trim();
      if (!cookie.isEmpty() && !name.equals(cookie.split("=", 2)[0].trim())) {
        kept.add(cookie);
      }
    }
    if (token != null) {
      kept.add(name + "=" + token);
    }
    if (kept.isEmpty()) {
      headers.remove("cookie");
    }
    else {
      headers.put("cookie", String.join("; ", kept));
    }
  }

  // Under Basic the token is the user half: prepareAuth's pair.
  private String pair(String token) {
    Object pass = Option.slotOption(this.rootctx, Option.authScheme(this.rootctx), "pass");
    String pair = Base64.getEncoder().encodeToString(
        (token + ":" + (pass instanceof String ? (String) pass : ""))
            .getBytes(StandardCharsets.UTF_8));
    register(pair);
    return pair;
  }

  // buy an access token by the exchange's grant. Concurrent callers share
  // the ONE in-flight purchase; the slot is cleared once settled, so the
  // next expiry buys a fresh token rather than replaying this result.
  private String buy() {
    // TEST MODE BUYS NOTHING. The test feature replaces the transport so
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

    SecretsBuy b;
    boolean mine = false;

    synchronized (this.lock) {
      if (this.buying != null) {
        b = this.buying;
      }
      else {
        b = new SecretsBuy();
        this.buying = b;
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

    String token = null;
    RuntimeException err = null;
    try {
      token = buyonce();
      register(token);
    }
    catch (RuntimeException e) {
      err = e;
    }

    synchronized (this.lock) {
      b.token = token;
      b.err = err;
      this.buying = null;
      if (err == null) {
        // Publish HERE, before the waiters wake: one writer, under the
        // lock - waiters consume the returned value.
        this.cred = token;
      }
    }
    b.done.countDown();

    if (err != null) {
      throw err;
    }
    return token;
  }

  // Every value this feature resolves or buys is a secret the SDK handles,
  // and none arrives under an option key the intake registration saw.
  private void register(String value) {
    Context ctx = this.rootctx;
    if (value != null && ctx != null && ctx.utility != null && ctx.utility.cleanAdd != null) {
      ctx.utility.cleanAdd.apply(ctx, value);
    }
  }

  private String buyonce() {
    SecretsExchange x = this.exchange;
    boolean client = GRANT_CLIENT.equals(x.grant);

    if (client) {
      String[][] held = {
        {this.clientid, CLIENT_ID, "exchange.clientid"},
        {this.clientsecret, CLIENT_SECRET, "exchange.clientsecret"},
      };
      for (String[] h : held) {
        if ("".equals(h[0])) {
          throw new Sekreto.SekretoError(
              "secrets: no client credentials: the provider chain has no '"
              + h[1] + "', and " + Option.featurePath("secrets", h[2]) + " is unset");
        }
      }
    }
    else if ("".equals(this.refresh)) {
      throw new Sekreto.SekretoError(
          "secrets: no refresh token: the provider chain has no '"
          + this.secretname + "', and " + Option.featurePath("secrets", "exchange.refresh")
          + " is unset");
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
    payload.put(x.request, this.refresh);

    Map<String, Object> headers = new LinkedHashMap<>();
    if (client) {
      headers.put("content-type", "application/x-www-form-urlencoded");
      headers.put("authorization", "Basic " + clientpair());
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
      res = exchangeFetch(at, fetchdef);
    }

    int status = FeatureOptions.fresStatus(res);
    if (200 > status || 300 <= status) {
      throw new Sekreto.SekretoError(
          "secrets: token exchange failed: " + status + " from " + url);
    }

    Object body = null;
    if (res instanceof Map) {
      Object jsonRaw = ((Map<String, Object>) res).get("json");
      if (jsonRaw instanceof Supplier) {
        body = ((Supplier<Object>) jsonRaw).get();
      }
      else {
        Object bodyRaw = ((Map<String, Object>) res).get("body");
        body = bodyRaw instanceof String ? Json.parse((String) bodyRaw) : bodyRaw;
      }
    }

    String token = "";
    if (body instanceof Map) {
      Object t = ((Map<String, Object>) body).get(x.response);
      token = t instanceof String ? (String) t : "";
    }

    if ("".equals(token)) {
      throw new Sekreto.SekretoError(
          "secrets: token exchange returned no '" + x.response + "' field from " + url);
    }

    long renewal = expiry(((Map<String, Object>) body).get("expires_in"));
    synchronized (this.lock) {
      this.renewat = renewal;
    }

    return token;
  }

  // RFC 6749 section 2.3.1: each half form-encoded before the pair is joined.
  private String clientpair() {
    String pair = Base64.getEncoder().encodeToString(
        (formPart(this.clientid) + ":" + formPart(this.clientsecret))
            .getBytes(StandardCharsets.UTF_8));
    register(pair);
    return pair;
  }

  private String grantbody() {
    String scope = this.exchange.scope;
    return "grant_type=" + GRANT_CLIENT + ("".equals(scope) ? "" : "&scope=" + formPart(scope));
  }

  // Renewed a minute early, as sekreto renews its own tokens, and never
  // within a second of the purchase. No expires_in sets no expiry.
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
      latch.await();
    }
    catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new Sekreto.SekretoError("secrets: interrupted while resolving");
    }
  }
}
