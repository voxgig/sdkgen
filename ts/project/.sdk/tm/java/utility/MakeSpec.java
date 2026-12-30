package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
final class MakeSpec {

  private MakeSpec() {}

  static Spec makeSpec(Context ctx) {
    Object outSpec = ctx.out.get("spec");
    // A PreSpec hook (validate) rejects the operation by placing its error
    // here; the pipeline raises it, and ctx.spec stays a request spec.
    if (outSpec instanceof RuntimeException) {
      throw (RuntimeException) outSpec;
    }
    if (outSpec instanceof Spec) {
      ctx.spec = (Spec) outSpec;
      return ctx.spec;
    }

    Map<String, Object> point = ctx.point;
    Utility utility = ctx.utility;

    Object base = specBase(ctx);
    Object prefix = Option.option(ctx, Option.OPTION.get("path.prefix"));
    Object suffix = Option.option(ctx, Option.OPTION.get("path.suffix"));

    Object parts = Struct.getprop(point, "parts");

    Map<String, Object> specmap = new LinkedHashMap<>();
    specmap.put("base", base instanceof String ? base : "");
    specmap.put("prefix", prefix instanceof String ? prefix : "");
    if (parts instanceof List) {
      specmap.put("parts", parts);
    }
    specmap.put("suffix", suffix instanceof String ? suffix : "");
    specmap.put("step", "start");
    ctx.spec = new Spec(specmap);

    ctx.spec.method = utility.prepareMethod.apply(ctx);

    // null-safe: an op outside the convention resolves NO method (see
    // PrepareMethod), which the allow list can never contain.
    if (!Option.allows(Option.option(ctx, Option.DERIVED.allowmethod), ctx.spec.method)) {
      String allowMethod = Option.allowText(Option.option(ctx, Option.OPTION.get("allow.method")));
      throw ctx.makeError("spec_method_allow",
          "Method \"" + ctx.spec.method + "\" not allowed by SDK option "
              + Option.path("allow.method") + " value: \"" + allowMethod + "\"");
    }

    ctx.spec.params = utility.prepareParams.apply(ctx);
    ctx.spec.query = utility.prepareQuery.apply(ctx);
    ctx.spec.headers = utility.prepareHeaders.apply(ctx);

    // A call's accept names one declared response type, and wins over the client's.
    if (ctx.ctrl != null && ctx.ctrl.accept != null) {
      String accept = Media.chosenMedia(point, ctx.ctrl.accept);
      if (accept == null) {
        String declared = String.join(", ", Media.declaredMedia(point));
        throw ctx.makeError("spec_accept_undeclared", "Accept \"" + ctx.ctrl.accept
            + "\" is not a response type operation \"" + ctx.op.name + "\" declares (declared: "
            + (declared.isEmpty() ? "none" : declared) + ").");
      }
      ctx.spec.headers.keySet().removeIf((key) -> "accept".equalsIgnoreCase(key));
      ctx.spec.headers.put("accept", accept);
    }

    if ("graphql".equals(Struct.getprop(point, "kind", null))) {
      // GraphQL addresses one endpoint: no path parts, no query string, and
      // the body carries the operation. prepareBody is skipped deliberately
      // — it builds only a REST body, whereas every GraphQL op
      // posts one, including load/list/remove.
      ctx.spec.body = utility.graphqlBody.apply(ctx);
      ctx.spec.path = "";
      // prepareQuery already copied the op's match arguments into the query
      // string. Those same values are bound as operation variables, so
      // leaving them would send /graphql?id=i1.
      ctx.spec.query = new LinkedHashMap<>();
      ctx.spec.headers.put("content-type", Graphql.GRAPHQL_CONTENT_TYPE);
    } else {
      ctx.spec.body = utility.prepareBody.apply(ctx);
      ctx.spec.path = utility.preparePath.apply(ctx);
    }

    if (ctx.ctrl.explain != null) {
      ctx.ctrl.explain.put("spec", ctx.spec);
    }

    // Whatever prepareAuth sets in the query, under whichever name, is a
    // credential, and so is what the caller sends under a scheme's name.
    Map<String, Object> query = new LinkedHashMap<>();
    if (ctx.spec.query != null) {
      query.putAll(ctx.spec.query);
    }
    List<String> names = PrepareHeaders.credentialNames(ctx, PrepareHeaders.configSets(ctx));

    Spec spec = utility.prepareAuth.apply(ctx);

    if (spec != null && spec.query != null) {
      spec.authquery = new ArrayList<>();
      for (Map.Entry<String, Object> entry : spec.query.entrySet()) {
        String key = entry.getKey();
        if (!query.containsKey(key) || !Objects.equals(query.get(key), entry.getValue())
            || names.contains(PrepareHeaders.placed("query", key))) {
          spec.authquery.add(key);
        }
      }
    }

    ctx.spec = spec;
    return spec;
  }

  // An operation that declares servers goes to the first, unless the caller
  // gave a base; any other goes to the client's base.
  private static Object specBase(Context ctx) {
    Object servers = Struct.getprop(ctx.point, "servers");
    Object server = servers instanceof List && !((List<Object>) servers).isEmpty()
        ? ((List<Object>) servers).get(0) : null;
    Object given = Struct.getprop(Option.option(ctx, Option.DERIVED.server), "base");
    if (null == server || !Boolean.FALSE.equals(null == given ? Boolean.TRUE : given)) {
      return Option.option(ctx, Option.OPTION.get("base"));
    }
    Origin.ServerUrl filled = Origin.serverUrl(ctx, server);
    if (!filled.missing().isEmpty()) {
      Object template = Struct.getprop(server, "template");
      throw ctx.makeError("server_var_required", "The server variable '" + filled.missing().get(0)
          + "' is required: operation \"" + (null == ctx.op ? "_" : ctx.op.name) + "\" is sent to "
          + (template instanceof String && !"".equals(template)
              ? template : Struct.getprop(server, "url"))
          + ", which has no default for it. Pass it in the SDK option "
          + Option.path("server.variable") + ".");
    }
    return filled.url();
  }
}
