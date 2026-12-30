package JAVAPACKAGE.core;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Supplier;

import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Graphql;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.PrepareHeaders;
import JAVAPACKAGE.utility.struct.Struct;

import static JAVAPACKAGE.utility.Option.DERIVED;
import static JAVAPACKAGE.utility.Option.OPTION;
import static JAVAPACKAGE.utility.Option.featureOption;
import static JAVAPACKAGE.utility.Option.option;

/**
 * Shared client runtime for the ProjectName SDK. The generated
 * ProjectNameSDK class extends this with the API-specific entity accessors;
 * everything transport- and pipeline-related lives here so features and
 * utilities can reference a fixed type.
 */
@SuppressWarnings({"unchecked"})
public abstract class SdkClient {

  public String mode = "live";
  public List<Feature> features = new ArrayList<>();

  // Builds the file sources a binary field or a raw body takes.
  public final BinarySources binary = new BinarySources(this);

  // The active binary feature, set by its init; every handle call is its.
  private BinaryDelegate binaryFeature;

  public BinaryDelegate binaryFeature() {
    return this.binaryFeature;
  }

  public void binaryFeature(BinaryDelegate feature) {
    this.binaryFeature = feature;
  }

  // Signs a redirect hop the transport follows; set by a signing feature.
  public interface Signer {
    Map<String, Object> sign(Context ctx, String url, Map<String, Object> fetchdef);
  }

  public Signer signer;

  private final Map<String, Object> options;
  protected Utility utility;
  protected Context rootctx;

  protected SdkClient(Map<String, Object> options) {
    this.utility = new Utility();

    // The process-wide config (sdkgen rung L2): read-only on the request path,
    // so every client shares one rather than rebuilding it.
    Map<String, Object> config = Config.sharedConfig();

    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("client", this);
    ctxmap.put("utility", this.utility);
    ctxmap.put("config", config);
    if (options != null) {
      ctxmap.put("options", options);
    }
    ctxmap.put("shared", new LinkedHashMap<String, Object>());

    this.rootctx = this.utility.makeContext.apply(ctxmap, null);

    this.options = this.utility.makeOptions.apply(this.rootctx);

    Context rootctx = this.rootctx;

    if (Boolean.TRUE.equals(featureOption(rootctx, "test", "active"))) {
      this.mode = "test";
    }

    // A copy, as the context is the caller's to reach: the client reads its
    // table, and options() copies the map the table was read from.
    this.rootctx.options = (Map<String, Object>) Struct.clone(this.options);

    // Add features in the resolved order (makeOptions puts an explicit list
    // order first, else defaults to test-first). Ordering matters: the `test`
    // feature installs the base mock transport and the features whose model
    // declares `transport: 'wrap'` wrap whatever is current, so `test`
    // must be added before them to sit at the base of the chain.
    List<Feature> extend = new ArrayList<>();
    Object extendRaw = option(rootctx, OPTION.get("extend"));
    if (extendRaw instanceof List) {
      for (Object f : (List<Object>) extendRaw) {
        if (f instanceof Feature) {
          extend.add((Feature) f);
        }
      }
    }
    List<Feature> placed = new ArrayList<>();
    Object featureOrderRaw = option(rootctx, DERIVED.featureorder);
    if (featureOrderRaw instanceof List) {
      for (Object fnameObj : (List<Object>) featureOrderRaw) {
        String fname = fnameObj instanceof String ? (String) fnameObj : null;
        if (fname == null || !Boolean.TRUE.equals(featureOption(rootctx, fname, "active"))) {
          continue;
        }
        Feature f = Config.makeFeature(fname);
        // An active name with no generated class is legal when an
        // extend-supplied instance carries that name (station's adopt
        // path): the instance takes the slot the order gives its name.
        Feature carried = null;
        if (f == null || !fname.equals(f.getName())) {
          for (Feature ef : extend) {
            if (fname.equals(ef.getName())) {
              carried = ef;
              break;
            }
          }
        }
        if (carried != null) {
          placed.add(carried);
          this.utility.featureAdd.apply(this.rootctx, carried);
        }
        else if (f != null) {
          this.utility.featureAdd.apply(this.rootctx, f);
        }
      }
    }

    // An extend feature is active by its option, else by its own flag.
    for (Feature f : extend) {
      Object fa = featureOption(rootctx, f.getName(), "active");
      boolean on = fa instanceof Boolean ? (Boolean) fa : f.getActive();
      if (placed.stream().noneMatch(p -> p == f) && on) {
        this.utility.featureAdd.apply(this.rootctx, f);
      }
    }

    // Base features init first, then the check of a bare request wraps their
    // transport, then signers, wherever they sit in the order, then the rest.
    List<Feature> rest = new ArrayList<>();
    List<Feature> signers = new ArrayList<>();
    for (Feature f : this.features) {
      ("sign".equals(transportRole(config, f)) ? signers : rest).add(f);
    }
    int at = 0;
    for (int i = 0; i < rest.size(); i++) {
      if ("base".equals(transportRole(config, rest.get(i)))) {
        at = i + 1;
      }
    }
    for (Feature f : rest.subList(0, at)) {
      this.utility.featureInit.apply(this.rootctx, f);
    }
    this.utility.fetcher = Origin.bareGuard(this.utility.fetcher);
    List<Feature> after = new ArrayList<>(signers);
    after.addAll(rest.subList(at, rest.size()));
    for (Feature f : after) {
      this.utility.featureInit.apply(this.rootctx, f);
    }

    this.utility.featureHook.apply(this.rootctx, "PostConstruct");
  }

  private static Object transportRole(Map<String, Object> config, Feature f) {
    return Struct.getpath(config, List.of("feature", f.getName(), "transport"));
  }

  public Map<String, Object> options() {
    Object out = Struct.clone(this.options);
    if (out instanceof Map) {
      return (Map<String, Object>) out;
    }
    return new LinkedHashMap<>();
  }

  public Utility getUtility() {
    return this.utility.copy();
  }

  public Context getRootCtx() {
    return this.rootctx;
  }

  public Map<String, Object> prepare(Map<String, Object> given) {
    Utility utility = this.utility;

    Map<String, Object> fetchargs;
    try {
      fetchargs = Plain.directArgs(given);
    }
    catch (IllegalArgumentException err) {
      throw utility.makeContext.apply(new LinkedHashMap<>(Map.of("opname", "prepare")), this.rootctx)
          .makeError("request_args_invalid", err.getMessage());
    }

    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("opname", "prepare");
    ctxmap.put("ctrl", PrepareHeaders.directCtrl(fetchargs));
    Context ctx = utility.makeContext.apply(ctxmap, this.rootctx);
    ctx.out.put("direct", fetchargs);

    Object pathRaw = Struct.getprop(fetchargs, "path");
    String path = pathRaw instanceof String ? (String) pathRaw : "";
    Object methodRaw = Struct.getprop(fetchargs, "method");
    String method = methodRaw instanceof String ? (String) methodRaw : "";
    if ("".equals(method)) {
      method = "GET";
    }
    method = method.toUpperCase(java.util.Locale.ROOT);

    if (!Option.allows(option(ctx, DERIVED.allowmethod), method)) {
      String allowMethod = Option.allowText(option(ctx, OPTION.get("allow.method")));
      throw ctx.makeError("spec_method_allow",
          "Method \"" + method + "\" not allowed by SDK option " + Option.path("allow.method")
              + " value: \"" + allowMethod + "\"");
    }

    Map<String, Object> params =
        utility.directParams.apply(ctx, path, Helpers.toMapAny(Struct.getprop(fetchargs, "params")));
    Map<String, Object> asked = Helpers.toMapAny(fetchargs.get("query"));
    Map<String, Object> query = asked == null ? new LinkedHashMap<>() : new LinkedHashMap<>(asked);

    Map<String, Object> headers = utility.prepareHeaders.apply(ctx);

    Object base = option(ctx, OPTION.get("base"));
    Object prefix = option(ctx, OPTION.get("path.prefix"));
    Object suffix = option(ctx, OPTION.get("path.suffix"));

    Map<String, Object> specmap = new LinkedHashMap<>();
    specmap.put("base", base instanceof String ? base : "");
    specmap.put("prefix", prefix instanceof String ? prefix : "");
    specmap.put("suffix", suffix instanceof String ? suffix : "");
    specmap.put("path", path);
    specmap.put("method", method);
    specmap.put("params", params);
    specmap.put("query", query);
    specmap.put("headers", headers);
    specmap.put("body", Struct.getprop(fetchargs, "body", null));
    specmap.put("step", "start");
    ctx.spec = new Spec(specmap);

    // A raw request has no point to declare its response type, so it asks
    // for the JSON it reads: an API that negotiates on Accept otherwise
    // answers in its own default format. A caller's own accept wins.
    if (ctx.spec.headers.keySet().stream().noneMatch(k -> "accept".equalsIgnoreCase(k))) {
      ctx.spec.headers.put("accept", "application/json");
    }

    utility.prepareAuth.apply(ctx);

    return utility.makeFetchDef.apply(ctx);
  }

  /**
   * Raw endpoint access is operator-controllable, like every entity op.
   * Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
   * either one reaches the same endpoint.
   */
  public Map<String, Object> direct(Map<String, Object> fetchargs) {
    if (!opAllowed("direct")) {
      return opDenied("direct");
    }

    return rawRequest(fetchargs);
  }

  /** Is this raw-access op permitted by the SDK's allow.op option? */
  private boolean opAllowed(String op) {
    return Option.allows(option(this.rootctx, DERIVED.allowop), op);
  }

  private Map<String, Object> opDenied(String op) {
    String allow = Option.allowText(option(this.rootctx, OPTION.get("allow.op")));
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("ok", false);
    out.put("err", new SdkError(op + "_allow",
        "ProjectNameSDK: " + op + ": operation not allowed by"
        + " SDK option " + Option.path("allow.op") + " value: \""
        + allow + "\"", null));
    return out;
  }

  /**
   * Raw GraphQL access: the pressure valve that makes the generated
   * surface's deliberate omissions (per-call selection sets, typed filter
   * builders, batching, subscriptions) livable — the whole schema stays
   * reachable.
   *
   * <p>Thin wrapper over the same prepare/fetch path direct uses, with the
   * one thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP
   * 200 as a top-level {@code errors} array, so status alone would report a
   * failed query as ok.
   *
   * <p>NOTE: like direct, this bypasses the feature pipeline: no feature hook
   * runs on this path.
   */
  public Map<String, Object> graphql(String query,
      Map<String, Object> variables, Map<String, Object> ctrl) {

    if (!opAllowed("graphql")) {
      return opDenied("graphql");
    }

    Map<String, Object> headers = new LinkedHashMap<>();
    headers.put("content-type", "application/json");

    Map<String, Object> body = new LinkedHashMap<>();
    body.put("query", query);
    body.put("variables", variables == null ? new LinkedHashMap<>() : variables);

    Map<String, Object> fetchargs = new LinkedHashMap<>();
    fetchargs.put("method", "POST");
    fetchargs.put("headers", headers);
    fetchargs.put("body", body);
    fetchargs.put("ctrl", ctrl == null ? new LinkedHashMap<>() : ctrl);

    Map<String, Object> res = rawRequest(fetchargs);

    // Errors are read BEFORE any status check: a GraphQL parse or validation
    // failure comes back as HTTP 400 carrying the standard { errors: [...] }
    // body, and the raw path represents a non-2xx as ok:false with no err —
    // so returning early on status would discard the server's own
    // diagnostics, which are the only useful part of that response.
    Object errors = Struct.getpath(res, List.of("data", "errors"));

    if (errors instanceof List && !((List<Object>) errors).isEmpty()) {
      Object first = ((List<Object>) errors).get(0);
      Object m = Struct.getprop(first, "message");
      String msg = m instanceof String && !((String) m).isEmpty()
          ? (String) m : "graphql error";
      SdkError failed = new SdkError(Graphql.graphqlErrorCode(first),
          "ProjectNameSDK: graphql: " + msg, this.rootctx);
      failed.status = (Integer) res.get("status");
      res.put("ok", false);
      res.put("err", this.utility.clean.apply(this.rootctx, failed));
      res.put("graphql", errors);
    }

    return res;
  }

  /**
   * Ungated request path shared by direct and graphql, each of which checks
   * its own allow.op token first. Private, rather than a flag on fetchargs:
   * a caller-supplied marker would let anyone opt straight back out of the
   * gate by passing it.
   */
  private Map<String, Object> rawRequest(Map<String, Object> given) {
    Utility utility = this.utility;

    Map<String, Object> out = new LinkedHashMap<>();

    // A raw request returns its failure rather than passing it through
    // makeError, so it is cleaned here.
    Map<String, Object> fetchdef;
    try {
      fetchdef = this.prepare(given);
    }
    catch (RuntimeException err) {
      out.put("ok", false);
      out.put("err", utility.clean.apply(this.rootctx, err));
      return out;
    }

    Map<String, Object> fetchargs = Plain.directArgs(given);
    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("opname", "direct");
    ctxmap.put("ctrl", PrepareHeaders.directCtrl(fetchargs));
    Context ctx = utility.makeContext.apply(ctxmap, this.rootctx);
    ctx.out.put("direct", fetchargs);

    Object url = fetchdef.get("url");
    Object fetched;
    try {
      fetched = utility.fetcher.fetch(ctx,
          url instanceof String ? (String) url : "", fetchdef);
    }
    catch (RuntimeException err) {
      out.put("ok", false);
      out.put("err", utility.clean.apply(ctx, err));
      return out;
    }

    if (fetched == null) {
      out.put("ok", false);
      out.put("err", ctx.makeError("direct_no_response", "response: undefined"));
      return out;
    }

    if (fetched instanceof Map) {
      Map<String, Object> fm = (Map<String, Object>) fetched;
      int status = Helpers.toInt(Struct.getprop(fm, "status"));
      Object headers = Struct.getprop(fm, "headers", null);

      // No-body responses (204, 304) and explicit zero content-length
      // must skip JSON parsing — parsing an empty body errors.
      String contentLength = "";
      if (headers instanceof Map) {
        Object cl = ((Map<String, Object>) headers).get("content-length");
        if (cl != null) {
          contentLength = String.valueOf(cl);
        }
      }
      boolean noBody = status == 204 || status == 304 || "0".equals(contentLength);
      boolean events = Media.isEventStream(status, headers);

      Object jsonData = null;
      RuntimeException bodyErr = null;
      if (!noBody) {
        Object jf = Struct.getprop(fm, "json");
        RuntimeException thrown = null;
        if (jf instanceof Supplier && Response.hasBody(fm)) {
          try {
            jsonData = ((Supplier<Object>) jf).get();
          }
          catch (RuntimeException e) {
            thrown = e;
          }
        }
        Object body = Struct.getprop(fm, "body");
        if ((thrown != null || Boolean.TRUE.equals(Struct.getprop(fm, "unreadable")))
            && !(events && body instanceof String)) {
          RuntimeException failed = status >= 200 && status < 300 ? null
              : ctx.makeError("request_status",
                  "request: " + status + ": " + Struct.getprop(fm, "statusText", ""));
          Object sent = fetchdef.get("headers");
          bodyErr = thrown == null
              ? Response.unreadableBody(ctx, status, headers, body, sent, failed)
              : Response.bodyError(ctx, status, headers, sent, failed, thrown);
        }
      }

      out.put("ok", bodyErr == null && status >= 200 && status < 300);
      out.put("status", status);
      out.put("headers", headers);
      out.put("data", jsonData);
      // Bytes are not text: decoding them would invent characters.
      Object text = noBody ? "" : Struct.getprop(fm, "body");
      if (text instanceof String
          && !Response.isBinaryResponse(null, Response.headerValue(headers, "content-type"))) {
        out.put("text", text);
        if (events && jsonData == null) {
          out.put("data", text);
        }
      }
      if (bodyErr != null) {
        if (bodyErr instanceof SdkError) {
          ((SdkError) bodyErr).status = status;
        }
        out.put("err", utility.clean.apply(ctx, bodyErr));
      }
      // No reader is handed on: a body direct() did not read is let go.
      Fetcher.release(fm);
      return out;
    }

    out.put("ok", false);
    out.put("err", ctx.makeError("direct_invalid", "invalid response type"));
    return out;
  }

  /** Builds SDK options with the test feature enabled (shared by testSDK). */
  protected static Map<String, Object> testOptions(
      Map<String, Object> testopts, Map<String, Object> sdkopts) {

    Map<String, Object> sopts = sdkopts == null
        ? new LinkedHashMap<>()
        : (Map<String, Object>) Struct.clone(sdkopts);

    Map<String, Object> topts = testopts == null
        ? new LinkedHashMap<>()
        : (Map<String, Object>) Struct.clone(testopts);
    topts.put("active", true);

    Struct.setpath(sopts, Option.path("feature") + ".test", new LinkedHashMap<String, Object>());
    for (Map.Entry<String, Object> e : topts.entrySet()) {
      Struct.setpath(sopts, Option.featurePath("test", e.getKey()), e.getValue());
    }

    return sopts;
  }
}
