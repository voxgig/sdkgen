package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.Collection;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
public final class PrepareHeaders {

  private PrepareHeaders() {}

  static Map<String, Object> prepareHeaders(Context ctx) {
    Object headers = Option.option(ctx, Option.OPTION.get("headers"));
    Map<String, Object> own = headers == null ? null : Helpers.toMapAny(Struct.clone(headers));
    if (own == null) {
      own = new LinkedHashMap<>();
    }

    // A call's own headers replace the client's of the same name, whatever its case.
    Map<String, Object> call = ctx.ctrl == null ? null : ctx.ctrl.headers;
    if (call != null) {
      Clean.addSensitiveOptions(Clean.cleanConfig(ctx), Map.of("headers", call));
      for (Map.Entry<String, Object> e : call.entrySet()) {
        dropHeaders(own, List.of(String.valueOf(e.getKey())));
        if (e.getValue() != null) {
          own.put(e.getKey(), e.getValue());
        }
      }
    }

    Map<String, Object> out = Media.headers(ctx.point, own);

    // A header argument replaces a default of the same name, whatever its case.
    for (Param.CallArg arg : Param.callArgs(ctx, "header")) {
      if (arg.val() != null) {
        dropHeaders(out, List.of(arg.wire()));
        out.put(arg.wire().toLowerCase(Locale.ROOT), Struct.stringify(arg.val()));
      }
    }

    // A cookie argument travels in the cookie header, form serialized and
    // percent-encoded, replacing a cookie of the same name among those the
    // caller's headers already send.
    List<Param.CallArg> sent = new ArrayList<>();
    for (Param.CallArg arg : Param.callArgs(ctx, "cookie")) {
      if (arg.val() != null) {
        sent.add(arg);
      }
    }
    if (!sent.isEmpty()) {
      List<String> names = new ArrayList<>();
      for (Param.CallArg arg : sent) {
        if (arg.val() instanceof Map<?, ?> map) {
          for (String key : Struct.keysof(map)) {
            names.add(Struct.escurl(key));
          }
        } else {
          names.add(arg.wire());
        }
      }
      List<String> kept = new ArrayList<>();
      for (String k : new ArrayList<>(out.keySet())) {
        if (k == null || !"cookie".equals(k.toLowerCase(Locale.ROOT))) {
          continue;
        }
        Object given = out.remove(k);
        if (given instanceof String) {
          kept.addAll(cookieKeep((String) given, names));
        }
      }
      for (Param.CallArg arg : sent) {
        String pair = cookiePair(arg.wire(), arg.val());
        if (!pair.isEmpty()) {
          kept.add(pair);
        }
      }
      if (!kept.isEmpty()) {
        out.put("cookie", String.join("; ", kept));
      }
    }

    return out;
  }

  // The form style of a cookie parameter: a list repeats the name, a map sends
  // its own keys, and every value is percent-encoded.
  private static String cookiePair(String wire, Object val) {
    List<String> pairs = new ArrayList<>();
    if (val instanceof List<?> items) {
      for (Object item : items) {
        pairs.add(wire + "=" + Struct.escurl(Struct.stringify(item)));
      }
    } else if (val instanceof Map<?, ?> map) {
      for (String key : Struct.keysof(map)) {
        pairs.add(Struct.escurl(key) + "=" + Struct.escurl(Struct.stringify(map.get(key))));
      }
    } else {
      pairs.add(wire + "=" + Struct.escurl(Struct.stringify(val)));
    }
    return String.join("; ", pairs);
  }

  // The caller's cookie pieces with the named cookies removed: a cookie is one
  // ;-delimited piece, whatever its value holds.
  static List<String> cookieKeep(String header, List<String> names) {
    List<String> kept = new ArrayList<>();
    for (String piece : header.split(";")) {
      String cookie = piece.trim();
      if (!cookie.isEmpty() && !names.contains(cookie.split("=", 2)[0].trim())) {
        kept.add(cookie);
      }
    }
    return kept;
  }

  public static void dropHeaders(Map<String, Object> headers, Collection<String> names) {
    Set<String> drop = new HashSet<>();
    for (String name : names) {
      drop.add(String.valueOf(name).toLowerCase(Locale.ROOT));
    }
    headers.keySet().removeIf(k -> k != null && drop.contains(k.toLowerCase(Locale.ROOT)));
  }

  /** The control of a direct call, with the headers it passes beside it over the control's own. */
  public static Map<String, Object> directCtrl(Map<String, Object> fetchargs) {
    Map<String, Object> ctrl = copied(Struct.getprop(fetchargs, "ctrl"));
    Map<String, Object> own = Helpers.toMapAny(Struct.getprop(fetchargs, "headers"));
    if (own != null) {
      Map<String, Object> headers = copied(ctrl.get("headers"));
      dropHeaders(headers, own.keySet());
      headers.putAll(own);
      ctrl.put("headers", headers);
    }
    return ctrl;
  }

  private static Map<String, Object> copied(Object val) {
    Map<String, Object> given = Helpers.toMapAny(val);
    return given == null ? new LinkedHashMap<>() : new LinkedHashMap<>(given);
  }

  /** The lower-case names of the headers a call passes itself. */
  public static List<String> ownHeaders(Context ctx) {
    List<String> own = new ArrayList<>();
    for (Param.CallArg arg : Param.callArgs(ctx, "header")) {
      if (arg.val() != null) {
        own.add(arg.wire().toLowerCase(Locale.ROOT));
      }
    }
    if (ctx.ctrl != null && ctx.ctrl.headers != null) {
      for (Map.Entry<String, Object> e : ctx.ctrl.headers.entrySet()) {
        if (e.getValue() != null) {
          own.add(String.valueOf(e.getKey()).toLowerCase(Locale.ROOT));
        }
      }
    }
    return own;
  }

  /** The lower-case names of the headers the schemes send a credential in. */
  public static List<String> schemeHeaders(Context ctx, List<Map<String, Object>> schemes,
      boolean lone) {
    List<Object> names = new ArrayList<>();
    for (Map<String, Object> scheme : schemes) {
      Object where = Struct.getprop(scheme.get("auth"), "in");
      if ("hmac".equals(scheme.get("kind"))) {
        names.add(Struct.getprop(scheme.get("hmac"), "header"));
      }
      else if (where == null || "header".equals(where)) {
        names.add(Struct.getprop(scheme.get("auth"), "name"));
        names.add(lone ? Option.option(ctx, Option.OPTION.get("auth.name")) : null);
      }
    }
    List<String> out = new ArrayList<>();
    for (Object name : names) {
      if (name instanceof String text && !text.isEmpty()) {
        out.add(text.toLowerCase(Locale.ROOT));
      }
    }
    return out;
  }

  /**
   * Beside a credential of the client's, a caller's header under a scheme's name
   * stays only where the call passes it or its scheme lacks a credential.
   */
  public static void dropCallerHeaders(Context ctx, Map<String, Object> headers, List<String> own,
      List<Map<String, Object>> lacking) {
    List<Map<String, Object>> schemes = Option.setSchemes(Option.declaredSet(ctx));
    boolean lone = 1 == schemes.size();
    List<String> names = schemeHeaders(ctx, schemes, lone);
    names.addAll(schemeHeaders(ctx, firstSchemes(ctx), false));
    names.removeAll(own);
    names.removeAll(schemeHeaders(ctx, lacking, lone));
    dropHeaders(headers, names);
  }

  // A redirect to another origin drops only the headers the registry knows.
  static void registerHeaders(Context ctx) {
    List<Map<String, Object>> schemes = Option.setSchemes(Option.declaredSet(ctx));
    List<String> names = schemeHeaders(ctx, schemes, 1 == schemes.size());
    for (Map<String, Object> set : configSets(ctx)) {
      names.addAll(schemeHeaders(ctx, Option.setSchemes(set), false));
    }
    for (Map.Entry<String, Object> e : ctx.spec.headers.entrySet()) {
      if (e.getValue() != null && names.contains(String.valueOf(e.getKey()).toLowerCase(Locale.ROOT))) {
        ctx.utility.cleanAdd.apply(ctx, Struct.stringify(e.getValue()));
      }
    }
  }

  // The schemes of the API's first set.
  static List<Map<String, Object>> firstSchemes(Context ctx) {
    List<Map<String, Object>> sets = configSets(ctx);
    return sets.isEmpty() ? List.of() : Option.setSchemes(sets.get(0));
  }

  private static List<Map<String, Object>> configSets(Context ctx) {
    List<Map<String, Object>> out = new ArrayList<>();
    Object sets = ctx.config == null ? null : ctx.config.get("sets");
    for (Object set : sets instanceof List<?> list ? list : List.of()) {
      if (set instanceof Map) {
        out.add((Map<String, Object>) set);
      }
    }
    return out;
  }
}
