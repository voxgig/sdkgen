package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.utility.struct.Struct;

public final class TransformRequest {

  private TransformRequest() {}

  static Object transformRequest(Context ctx) {
    if (ctx.spec != null) {
      ctx.spec.step = "reqform";
    }

    // A hook may have set it.
    ctx.reqdata = Helpers.toMapAny(Plain.plain(ctx.reqdata));
    Object reqdata = omit(ctx.reqdata, routedArgNames(ctx));

    Map<String, Object> transform =
        Helpers.toMapAny(Struct.getprop(ctx.point, "transform"));
    if (transform == null) {
      return stripAction(reqdata);
    }

    Object reqform = Struct.getprop(transform, "req", null);
    if (reqform == null) {
      return stripAction(reqdata);
    }

    Map<String, Object> data = new LinkedHashMap<>();
    String path = TransformResponse.formPath(reqform);
    if (path != null) {
      // A copy, since a step or a hook may write into the body.
      data.put("reqdata", reqdata);
      return stripAction(Struct.clone(Struct.getpath(data, path)));
    }

    List<String[]> fields = bodyFields(reqform);

    data.put("reqdata", canonical(reqdata, fields));

    return stripAction(passThrough(ctx, reqdata, Struct.transform(data, reqform), fields));
  }

  private static final Pattern FIELD_REF = Pattern.compile("^`reqdata\\.([A-Za-z_][A-Za-z0-9_]*)`$");

  // The {original, canonical} name pairs of a request transform that maps each
  // top-level body field to one request data field; null for any other shape.
  private static List<String[]> bodyFields(Object reqform) {
    if (!(reqform instanceof Map) || ((Map<?, ?>) reqform).isEmpty()) {
      return null;
    }
    List<String[]> fields = new ArrayList<>();
    for (Map.Entry<?, ?> e : ((Map<?, ?>) reqform).entrySet()) {
      Matcher m = e.getValue() instanceof String ? FIELD_REF.matcher((String) e.getValue()) : null;
      if (m == null || !m.matches()) {
        return null;
      }
      fields.add(new String[] { String.valueOf(e.getKey()), m.group(1) });
    }
    return fields;
  }

  // The request data with each field given only under its original name copied
  // to its canonical name, which the transform reads.
  private static Object canonical(Object data, List<String[]> fields) {
    if (fields == null || !(data instanceof Map)) {
      return data;
    }
    Map<?, ?> src = (Map<?, ?>) data;
    Map<String, Object> out = null;
    for (String[] f : fields) {
      if (!f[0].equals(f[1]) && src.get(f[1]) == null && src.get(f[0]) != null) {
        if (out == null) {
          out = new LinkedHashMap<>();
          for (Map.Entry<?, ?> e : src.entrySet()) {
            out.put(String.valueOf(e.getKey()), e.getValue());
          }
        }
        out.put(f[1], src.get(f[0]));
      }
    }
    return out == null ? data : out;
  }

  // The request data read the way the transform reads it, as a copy holding
  // each field of a flat transform under its canonical name only.
  @SuppressWarnings("unchecked")
  public static Map<String, Object> canonicalRequest(Object point, Map<String, Object> data) {
    Map<String, Object> transform = Helpers.toMapAny(Struct.getprop(point, "transform"));
    List<String[]> fields = transform == null ? null : bodyFields(Struct.getprop(transform, "req", null));
    if (fields == null || data == null) {
      return data;
    }
    Map<String, Object> out = new LinkedHashMap<>((Map<String, Object>) canonical(data, fields));
    Set<String> canons = new HashSet<>();
    for (String[] f : fields) {
      canons.add(f[1]);
    }
    for (String[] f : fields) {
      if (!canons.contains(f[0])) {
        out.remove(f[0]);
      }
    }
    return out;
  }

  // A field the point neither sends nor routes keeps the name the caller gave.
  @SuppressWarnings("unchecked")
  private static Object passThrough(Context ctx, Object data, Object body, List<String[]> fields) {
    Object kind = ctx.point == null ? null : Struct.getpath(ctx.point, List.of("body", "kind"));
    if (fields == null || !(data instanceof Map) || !(body instanceof Map) ||
        "form".equals(kind) || "multipart".equals(kind)) {
      return body;
    }
    Set<String> known = pointNames(ctx.point);
    for (String[] f : fields) {
      known.add(f[0]);
      known.add(f[1]);
    }
    Map<String, Object> out = (Map<String, Object>) body;
    for (Map.Entry<?, ?> e : ((Map<?, ?>) data).entrySet()) {
      String key = String.valueOf(e.getKey());
      if (!out.containsKey(key) && !known.contains(key) && !key.startsWith("$")) {
        out.put(key, e.getValue());
      }
    }
    return out;
  }

  // Every name, in either spelling, of a point's arguments and its id alias.
  private static Set<String> pointNames(Object point) {
    Set<String> names = new HashSet<>();
    if (point == null) {
      return names;
    }
    for (String kind : List.of("params", "header", "cookie", "query")) {
      Object defs = Struct.getpath(point, List.of("args", kind));
      if (defs instanceof List) {
        for (Object ad : (List<?>) defs) {
          for (String key : List.of("name", "orig")) {
            if (Struct.getprop(ad, key, null) instanceof String n) {
              names.add(n);
            }
          }
        }
      }
    }
    if (Struct.getprop(point, "alias", null) instanceof Map<?, ?> alias) {
      for (Map.Entry<?, ?> e : alias.entrySet()) {
        names.add(String.valueOf(e.getKey()));
        if (e.getValue() instanceof String n) {
          names.add(n);
        }
      }
    }
    return names;
  }

  // `$action` selects the point (see MakePoint); it is never an API field, so
  // the body is a copy without it. The caller's map is left untouched.
  private static Object stripAction(Object reqdata) {
    return omit(reqdata, List.of("$action"));
  }

  // A header, cookie or query argument travels where PrepareHeaders or
  // PrepareQuery sends it, and a `path` one in the URL, so the body is built
  // from the request data without it, unless the point marks it as a field the
  // body keeps.
  private static List<String> routedArgNames(Context ctx) {
    List<String> names = new ArrayList<>();
    for (String kind : List.of("header", "cookie", "query", "path")) {
      for (Param.CallArg arg : Param.callArgs(ctx, kind)) {
        if (!fieldArg(ctx, arg.name())) {
          names.add(arg.name());
        }
      }
    }
    return names;
  }

  private static boolean fieldArg(Context ctx, String name) {
    for (String kind : List.of("header", "cookie", "query")) {
      Object defs = ctx.point == null ? null : Struct.getpath(ctx.point, List.of("args", kind));
      if (defs instanceof List) {
        for (Object ad : (List<?>) defs) {
          if (name.equals(Struct.getprop(ad, "name", null)) &&
              Boolean.TRUE.equals(Struct.getprop(ad, "field", null))) {
            return true;
          }
        }
      }
    }
    return false;
  }

  private static Object omit(Object reqdata, List<String> names) {
    if (!(reqdata instanceof Map) || names.stream().noneMatch(((Map<?, ?>) reqdata)::containsKey)) {
      return reqdata;
    }
    Map<String, Object> body = new LinkedHashMap<>();
    for (Map.Entry<?, ?> e : ((Map<?, ?>) reqdata).entrySet()) {
      if (!names.contains(e.getKey())) {
        body.put(String.valueOf(e.getKey()), e.getValue());
      }
    }
    return body;
  }
}
