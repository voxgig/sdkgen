
import {
  Content,
  File,
  Folder,
  cmp,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


import { javaPackage } from './utility_java'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  const javapackage = javaPackage(model)

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({ javapackage, suppressed: authFact.suppressed, wheres, basic }))
    })
  })
})


function render(spec: {
  javapackage: string, suppressed: boolean, wheres: string[], basic: boolean
}): string {
  const jp = spec.javapackage

  if (spec.suppressed) {
    return `package ${jp}.utility;

import ${jp}.core.Context;
import ${jp}.core.Spec;

// This SDK is configured with authentication off, so there is no credential
// to place. The class stays in the pipeline because Register wires
// prepareAuth unconditionally and MakeSpec calls it on every request.
final class PrepareAuth {

  private PrepareAuth() {}

  static Spec prepareAuth(Context ctx) {
    Spec spec = ctx.spec;
    if (spec == null) {
      throw ctx.makeError("auth_no_spec",
          "Expected context spec property to be defined.");
    }

    return spec;
  }
}
`
  }

  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  const imports = [
    ...(spec.basic ? [
      'import java.nio.charset.StandardCharsets;',
      'import java.util.ArrayList;',
      'import java.util.Base64;',
    ] : ['import java.util.ArrayList;']),
    'import java.util.Collections;',
    'import java.util.LinkedHashMap;',
    'import java.util.List;',
    'import java.util.Locale;',
    'import java.util.Map;',
  ].join('\n')

  return `package ${jp}.utility;

${imports}

import ${jp}.core.Context;
import ${jp}.core.Spec;

@SuppressWarnings({"unchecked"})
final class PrepareAuth {

  private PrepareAuth() {}
${cookie ? `
  static final String COOKIE_HEADER = "cookie";
` : ''}
  record Placement(String where, String declared, String name, String prefix) {}

  record Send(Placement at, String value) {}

  // Where a scheme sends its credential, and under what name. A set of one
  // scheme takes the client's auth.name and auth.prefix options, beneath which
  // make-options sets the scheme's own.
  static Placement placement(Context ctx, Map<String, Object> scheme, boolean lone) {
    Object auth = scheme.get("auth");
    Map<String, Object> amap = auth instanceof Map ? (Map<String, Object>) auth : Map.of();
    String where = amap.get("in") instanceof String in && !in.isEmpty() ? in : "header";
    String declared = fold(where, amap.get("name") instanceof String n ? n : "");
    String name = declared;
    Object prefix = amap.get("prefix");
    if (lone) {
      Object asked = Option.option(ctx, Option.OPTION.get("auth.name"));
      if (asked instanceof String a && !a.isEmpty()) {
        name = fold(where, a);
      }
      prefix = Option.option(ctx, Option.OPTION.get("auth.prefix"));
    }
    return new Placement(where, declared, name, prefix instanceof String p ? p : "");
  }

  private static String fold(String where, String name) {
    return "header".equals(where) ? name.toLowerCase(Locale.ROOT) : name;
  }

  // Sets the credential under a name, or with none removes it.
  static void place(Context ctx, String where, String name, Object value) {
    Spec spec = ctx.spec;
${query ? `
    if ("query".equals(where)) {
      if (null == value) {
        spec.query.remove(name);
      }
      else {
        spec.query.put(name, value);
      }
      return;
    }
` : ''}${cookie ? `
    // A cookie has no header of its own: its pair sits in the cookie header.
    if ("cookie".equals(where)) {
      Object existing = spec.headers.get(COOKIE_HEADER);
      List<String> kept = existing instanceof String text && !text.isEmpty()
          ? PrepareHeaders.cookieKeep(text, List.of(name)) : new ArrayList<>();
      if (value instanceof String text) {
        kept.add(name + "=" + text);
      }
      if (kept.isEmpty()) {
        spec.headers.remove(COOKIE_HEADER);
      }
      else {
        spec.headers.put(COOKIE_HEADER, String.join("; ", kept));
      }
      return;
    }
` : ''}
    PrepareHeaders.dropHeaders(spec.headers, List.of(name));
    if (null != value) {
      spec.headers.put(name, value);
    }
  }

  // What a scheme sends from the options. The secrets feature resolves at the
  // transport, after this step, and places what it resolved for the call there:
  // a value it held from an earlier call may since have been retracted.
  static String credential(Context ctx, Map<String, Object> scheme) {${spec.basic ? `
    // HTTP Basic joins the user and the password, base64-encoded. The password
    // may be empty (RFC 7617): Lob, for one, documents the key as the user with
    // a blank password (\`curl -u key:\`).
    if ("basic".equals(scheme.get("kind"))) {
      String user = optionValue(ctx, Option.slotId(scheme, "user"));
      if (user.isEmpty()) {
        return "";
      }
      String b64 = Base64.getEncoder().encodeToString(
          (user + ":" + optionValue(ctx, Option.slotId(scheme, "pass"))).getBytes(StandardCharsets.UTF_8));
      // The joined, encoded pair is a wire form neither credential's own
      // registration covers.
      ctx.utility.cleanAdd.apply(ctx, b64);
      return b64;
    }
` : ''}
    return optionValue(ctx, Option.slotId(scheme, null));
  }

  private static String optionValue(Context ctx, String id) {
    Object value = null == id ? null : Option.option(ctx, Option.OPTION.get(id));
    return value instanceof String text ? text : "";
  }

  // Whether a call's or a caller's headers hold the one a scheme sends its credential in.
  private static boolean carries(Context ctx, Map<String, Object> scheme, boolean lone,
      List<String> held) {
    return !Collections.disjoint(PrepareHeaders.schemeHeaders(ctx, List.of(scheme), lone), held);
  }

  // Whether the set's credential went onto this request, kept on the call's
  // context for the error a 401 or 403 becomes, with the feature it needed and
  // lacked. A scheme this step did not place counts as sent where the caller's
  // own header carries it, and with every one so carried there is no mark. None
  // where the secrets or station feature places the credential, later and
  // perhaps on another thread.
  static void credentialMark(Context ctx, Map<String, Object> set,
      List<Map<String, Object>> lacking, List<String> carried, String feature) {
    if (null == ctx.out || Option.secretsActive(ctx)) {
      return;
    }
    boolean lone = 1 == Option.setSchemes(set).size();
    List<Map<String, Object>> missing = new ArrayList<>();
    for (Map<String, Object> scheme : lacking) {
      if (!carries(ctx, scheme, lone, carried)) {
        missing.add(scheme);
      }
    }
    if (missing.isEmpty()) {
      if (lacking.isEmpty()) {
        Map<String, Object> mark = new LinkedHashMap<>();
        mark.put("sent", true);
        ctx.out.put("credential", mark);
      }
      return;
    }
    List<Object> needs = new ArrayList<>();
    Object options = null == set ? null : set.get("option");
    for (Object id : options instanceof List ? (List<Object>) options : List.of()) {
      if (id instanceof String text) {
        needs.add(Option.path(text));
      }
    }
    List<String> theirs = new ArrayList<>();
    for (Map<String, Object> scheme : missing) {
      Object slot = scheme.get("slot");
      for (Object id : slot instanceof Map ? ((Map<String, Object>) slot).values() : List.of()) {
        if (id instanceof String text) {
          theirs.add(Option.path(text));
        }
      }
    }
    List<Object> unset = new ArrayList<>();
    for (Object need : needs) {
      Object value = Option.optionAt(ctx, (String) need);
      if (theirs.contains(need) && !(value instanceof String text && !text.isEmpty())) {
        unset.add(need);
      }
    }
    Map<String, Object> mark = new LinkedHashMap<>();
    mark.put("sent", false);
    mark.put("off", Boolean.FALSE.equals(Option.option(ctx, Option.OPTION.get("auth.active"))));
    mark.put("needs", needs);
    mark.put("unset", unset);
    if (null != feature) {
      mark.put("feature", feature);
    }
    ctx.out.put("credential", mark);
  }

  static Spec prepareAuth(Context ctx) {
    Spec spec = ctx.spec;
    if (spec == null) {
      throw ctx.makeError("auth_no_spec",
          "Expected context spec property to be defined.");
    }

    Map<String, Object> set = Option.declaredSet(ctx);
    List<Map<String, Object>> schemes = Option.setSchemes(set);
    boolean lone = 1 == schemes.size();
    boolean off = Boolean.FALSE.equals(Option.option(ctx, Option.OPTION.get("auth.active")));
    List<String> own = PrepareHeaders.ownHeaders(ctx);
    PrepareHeaders.registerHeaders(ctx);
${query || cookie ? `
    // Every query parameter and cookie the API's first set and this set send
    // under is this step's, and what it does not send there goes: a credential
    // left under one would travel beside the set's.
    List<Map<String, Object>> first = PrepareHeaders.firstSchemes(ctx);
    List<Map<String, Object>> each = new ArrayList<>(first);
    each.addAll(schemes);
    for (int i = 0; i < each.size(); i++) {
      Placement at = placement(ctx, each.get(i), lone && first.size() <= i);
      if (!"header".equals(at.where())) {
        place(ctx, at.where(), at.declared(), null);
        place(ctx, at.where(), at.name(), null);
      }
    }
` : ''}
    // A client with auth switched off sends no credential, and is marked
    // before its set is read.
    boolean marked = off;
    boolean signed = false;
    List<Send> sends = new ArrayList<>();
    List<Map<String, Object>> lacking = new ArrayList<>();
    String feature = null;
    for (Map<String, Object> scheme : schemes) {
      // A call's own header under the scheme's name is its credential.
      boolean owned = carries(ctx, scheme, lone, own);
      if (off) {
        if (!owned) {
          lacking.add(scheme);
        }
        continue;
      }

      // The hmac feature writes the signature on each attempt, after this step.
      boolean signs = "hmac".equals(scheme.get("kind"));
      if (signs && Boolean.TRUE.equals(Option.featureOption(ctx, "hmac", "active"))) {
        signed = true;
        continue;
      }

      marked = true;
      if (owned) {
        continue;
      }
      if (signs) {
        lacking.add(scheme);
        feature = null == feature ? "hmac" : feature;
        continue;
      }

      Placement at = placement(ctx, scheme, lone);
      String cred = credential(ctx, scheme);
      if (cred.isEmpty()) {
        lacking.add(scheme);
        // A token is bought by the secrets feature where the caller holds none.
        if (null == feature && "secrets".equals(scheme.get("feature"))) {
          feature = "secrets";
        }
      }
      else {
        // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
        // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
        boolean joined = "header".equals(at.where()) && !at.prefix().isEmpty();
        sends.add(new Send(at, joined ? at.prefix() + " " + cred : cred));
      }
    }

    if (signed || !sends.isEmpty()) {
      PrepareHeaders.dropCallerHeaders(ctx, spec.headers, own, lacking);
    }
    // What the caller's own headers carry, read before the credentials go in.
    List<String> carried = new ArrayList<>();
    for (String name : spec.headers.keySet()) {
      carried.add(String.valueOf(name).toLowerCase(Locale.ROOT));
    }
    for (Send send : sends) {
      place(ctx, send.at().where(), send.at().name(), send.value());
    }

    if (marked) {
      credentialMark(ctx, set, lacking, carried, feature);
    }
    return spec;
  }
}
`
}


export {
  PrepareAuth
}
