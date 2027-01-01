package JAVAPACKAGE.utility;

import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.function.BiConsumer;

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
    Map<String, Object> call = ownHeaders(ctx);
    Clean.addSensitiveOptions(Clean.cleanConfig(ctx), Map.of("headers", call));
    for (Map.Entry<String, Object> e : call.entrySet()) {
      dropHeaders(own, List.of(String.valueOf(e.getKey())));
      if (e.getValue() != null) {
        own.put(e.getKey(), e.getValue());
      }
    }

    Map<String, Object> out = Media.headers(ctx.point, own);

    // A header argument replaces a default of the same name, whatever its case.
    for (Param.CallArg arg : carriedArgs(ctx, "header")) {
      dropHeaders(out, List.of(arg.wire()));
      out.put(arg.wire().toLowerCase(Locale.ROOT), Plain.headerText(arg.wire(), arg.val()));
    }

    // A cookie argument travels in the cookie header, form serialized and
    // percent-encoded, replacing a same-named cookie the caller's headers send.
    List<String> names = new ArrayList<>();
    List<String> pairs = new ArrayList<>();
    for (Param.CallArg arg : carriedArgs(ctx, "cookie")) {
      if (arg.val() instanceof Map<?, ?> map) {
        for (String key : Struct.keysof(map)) {
          names.add(Struct.escurl(key));
        }
      } else {
        names.add(arg.wire());
      }
      String pair = cookiePair(arg.wire(), arg.val());
      if (!pair.isEmpty()) {
        pairs.add(pair);
      }
    }
    // One cookie header goes out, however often the caller spells its name.
    long spelled = out.keySet().stream().filter("cookie"::equalsIgnoreCase).count();
    if (!names.isEmpty() || 1 < spelled) {
      List<String> cookies = sentCookies(out, names);
      cookies.addAll(pairs);
      setCookies(out, cookies);
    }

    return out;
  }

  // An argument that the entity's match holds gives way to the call's own headers.
  static List<Param.CallArg> carriedArgs(Context ctx, String kind) {
    Map<String, Object> headers = ownHeaders(ctx);
    List<String> own = new ArrayList<>();
    headers.keySet().forEach((name) -> own.add(placed("header", name)));
    sentCookies(headers, List.of()).forEach((cookie) -> own.add(placed("cookie", parted(cookie)[0])));
    return Param.callArgs(ctx, kind).stream().filter((arg) -> arg.val() != null
        && !(arg.held() && own.contains(placed(kind, arg.wire())))).toList();
  }

  // The form style of a cookie parameter: a list repeats the name, a map sends
  // its own keys, and every value is percent-encoded.
  private static String cookiePair(String wire, Object val) {
    List<String> pairs = new ArrayList<>();
    if (val instanceof List<?> items) {
      for (Object item : items) {
        pairs.add(wire + "=" + Struct.escurl(Plain.wireText(item)));
      }
    } else if (val instanceof Map<?, ?> map) {
      for (String key : Struct.keysof(map)) {
        pairs.add(Struct.escurl(key) + "=" + Struct.escurl(Plain.wireText(map.get(key))));
      }
    } else {
      pairs.add(wire + "=" + Struct.escurl(Plain.wireText(val)));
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

  /** The cookies these headers send, however the header is spelled, less the named ones. */
  public static List<String> sentCookies(Map<String, Object> headers, List<String> names) {
    List<String> out = new ArrayList<>();
    for (Map.Entry<String, Object> e : headers.entrySet()) {
      if ("cookie".equalsIgnoreCase(e.getKey()) && e.getValue() instanceof String text) {
        out.addAll(cookieKeep(text, names));
      }
    }
    return out;
  }

  public static void setCookies(Map<String, Object> headers, List<String> cookies) {
    dropHeaders(headers, List.of("cookie"));
    if (!cookies.isEmpty()) {
      headers.put("cookie", String.join("; ", cookies));
    }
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
      Map<String, Object> headers = copied(Plain.headerMap(ctrl.get("headers")));
      dropHeaders(headers, own.keySet());
      headers.putAll(own);
      ctrl.put("headers", headers);
    }
    return ctrl;
  }

  static Map<String, Object> ownHeaders(Context ctx) {
    return copied(ctx.ctrl == null ? null : Plain.headerMap(ctx.ctrl.headers));
  }

  private static Map<String, Object> copied(Object val) {
    Map<String, Object> given = Helpers.toMapAny(val);
    return given == null ? new LinkedHashMap<>() : new LinkedHashMap<>(given);
  }

  // A name after the place it is sent in. A header's has no case; a cookie's
  // and a query parameter's have one.
  static String placed(String where, String name) {
    return where + ":" + ("header".equals(where) ? String.valueOf(name).toLowerCase(Locale.ROOT) : name);
  }

  private static String[] parted(String pair) {
    String[] parts = pair.split("=", 2);
    return new String[] { parts[0].trim(), 2 == parts.length ? parts[1].trim() : "" };
  }

  private static String unescaped(String text) {
    try {
      return URLDecoder.decode(text.replace("+", "%2B"), StandardCharsets.UTF_8);
    } catch (IllegalArgumentException err) {
      return text;
    }
  }

  private static List<String[]> pathQuery(Object path) {
    List<String[]> out = new ArrayList<>();
    String query = path instanceof String text ? MakeUrl.partUrl(text)[1] : "";
    for (String piece : query.isEmpty() ? new String[0] : query.substring(1).split("&")) {
      if (!piece.isEmpty()) {
        String[] pair = parted(piece);
        out.add(new String[] { unescaped(pair[0]), pair[1] });
      }
    }
    return out;
  }

  private static List<String> namesIn(Map<String, Object> headers, Map<String, Object> query, Object path) {
    List<String> out = new ArrayList<>();
    BiConsumer<String, Map<String, Object>> given = (where, bag) -> bag.forEach((name, val) -> {
      if (val != null) {
        out.add(placed(where, name));
      }
    });
    given.accept("header", headers);
    given.accept("query", query);
    sentCookies(headers, List.of()).forEach((cookie) -> out.add(placed("cookie", parted(cookie)[0])));
    pathQuery(path).forEach((pair) -> out.add(placed("query", pair[0])));
    return out;
  }

  /**
   * The names a call passes itself: in its headers, its declared header and
   * cookie arguments, the query of a direct call or of the path, and the headers
   * that its link states. A query argument gives way to the client's credential:
   * the types name it, so a call may pass a placeholder there.
   */
  public static List<String> ownNames(Context ctx) {
    Object direct = ctx.out == null ? null : ctx.out.get("direct");
    Object path = Struct.getprop(direct, "path", Struct.getprop(ctx.point, "orig", null));
    List<String> own = namesIn(ownHeaders(ctx),
        copied(Struct.getprop(direct, "query", null)), path);
    for (String where : List.of("header", "cookie")) {
      for (Param.CallArg arg : carriedArgs(ctx, where)) {
        if ("cookie".equals(where)) {
          for (String cookie : cookieKeep(cookiePair(arg.wire(), arg.val()), List.of())) {
            own.add(placed(where, parted(cookie)[0]));
          }
        } else {
          own.add(placed(where, arg.wire()));
        }
      }
    }
    own.addAll(namesIn(copied(Struct.getprop(direct, "headers", null)), Map.of(), null));
    return own;
  }

  static List<String> sentNames(Context ctx) {
    return namesIn(ctx.spec.headers, ctx.spec.query, ctx.spec.path);
  }

  public static List<String> schemeNames(Context ctx, List<Map<String, Object>> schemes, boolean lone) {
    Object asked = lone ? Option.option(ctx, Option.OPTION.get("auth.name")) : null;
    List<String> out = new ArrayList<>();
    for (Map<String, Object> scheme : schemes) {
      boolean signs = "hmac".equals(scheme.get("kind"));
      Object in = signs ? null : Struct.getprop(scheme.get("auth"), "in", null);
      Object name = Struct.getprop(scheme.get(signs ? "hmac" : "auth"), signs ? "header" : "name", null);
      for (Object each : new Object[] { name, signs ? null : asked }) {
        if (each instanceof String text && !text.isEmpty()) {
          out.add(placed(in instanceof String where ? where : "header", text));
        }
      }
    }
    return out;
  }

  // The names these sets and the client's own send a credential under.
  static List<String> credentialNames(Context ctx, List<Map<String, Object>> sets) {
    List<Map<String, Object>> schemes = Option.setSchemes(Option.declaredSet(ctx));
    List<String> out = schemeNames(ctx, schemes, 1 == schemes.size());
    for (Map<String, Object> set : sets) {
      out.addAll(schemeNames(ctx, Option.setSchemes(set), false));
    }
    return out;
  }

  /**
   * Beside a credential of the client's, what the caller set under a scheme's
   * name stays only where the call passes it or its scheme lacks a credential.
   * Takes the rest out of the headers, and returns the query parameters that go.
   */
  public static List<String> dropCaller(Context ctx, Map<String, Object> headers, List<String> own,
      List<Map<String, Object>> lacking) {
    List<String> names = credentialNames(ctx, configSets(ctx).stream().limit(1).toList());
    names.removeAll(own);
    names.removeAll(schemeNames(ctx, lacking, 1 == Option.setSchemes(Option.declaredSet(ctx)).size()));
    dropHeaders(headers, sentIn("header", names));
    List<String> cookies = sentCookies(headers, sentIn("cookie", names));
    if (cookies.size() < sentCookies(headers, List.of()).size()) {
      setCookies(headers, cookies);
    }
    return sentIn("query", names);
  }

  private static List<String> sentIn(String where, List<String> names) {
    return names.stream().filter((name) -> name.startsWith(where + ":"))
        .map((name) -> name.substring(where.length() + 1)).toList();
  }

  private static void registerNamed(Context ctx, List<String> names, String name, Object... values) {
    for (Object val : values) {
      if (val != null && names.contains(name)) {
        ctx.utility.cleanAdd.apply(ctx, Plain.wireText(val));
      }
    }
  }

  // A value the caller sends under a scheme's name is a credential: a redirect
  // to another origin and a cleaned copy drop only what the registry knows. A
  // parameter the call does not pass itself may yet give way to what the
  // secrets feature resolves, so that feature registers those it leaves.
  static void registerCaller(Context ctx, List<String> own) {
    List<String> names = credentialNames(ctx, configSets(ctx));
    ctx.spec.headers.forEach((name, val) -> registerNamed(ctx, names, placed("header", name), val));
    for (String cookie : sentCookies(ctx.spec.headers, List.of())) {
      String[] pair = parted(cookie);
      registerNamed(ctx, names, placed("cookie", pair[0]), pair[1], unescaped(pair[1]));
    }
    boolean resolves = Boolean.TRUE.equals(Option.featureOption(ctx, "secrets", "active"));
    ctx.spec.query.forEach((name, val) -> {
      if (!resolves || own.contains(placed("query", name))) {
        registerNamed(ctx, names, placed("query", name), val);
      }
    });
    registerQuery(ctx, ctx.spec.path, ctx.spec.params);
  }

  /** Registers what the query of a URL or a path carries under a scheme's name. */
  public static void registerQuery(Context ctx, Object url, Map<String, Object> params) {
    List<String> names = credentialNames(ctx, configSets(ctx));
    for (String[] pair : pathQuery(url)) {
      String name = placed("query", pair[0]);
      if (pair[1].matches("\\{.*\\}")) {
        registerNamed(ctx, names, name,
            Struct.getprop(params, pair[1].substring(1, pair[1].length() - 1), null));
      } else {
        registerNamed(ctx, names, name, pair[1], unescaped(pair[1]));
      }
    }
  }

  static List<Map<String, Object>> configSets(Context ctx) {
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
