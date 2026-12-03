package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.utility.struct.Struct;

final class Param {

  private Param() {}

  static Object param(Context ctx, Object paramdef) {
    int pt = Struct.typify(paramdef);

    String key;
    if (0 < (Struct.T_string & pt)) {
      key = paramdef instanceof String ? (String) paramdef : "";
    }
    else {
      Object k = Struct.getprop(paramdef, "name");
      key = k instanceof String ? (String) k : "";
    }

    String akey = alias(ctx.point, key);
    if (ctx.spec != null && !"".equals(akey)
        && Struct.getprop(ctx.reqmatch, key, null) == null
        && Struct.getprop(ctx.match, key, null) == null) {
      ctx.spec.alias.put(akey, key);
    }

    return paramValue(ctx, ctx.point, key);
  }

  // The name a point gives a parameter in the call, if it renames it.
  private static String alias(Map<String, Object> point, String key) {
    if (point != null) {
      Map<String, Object> alias = Helpers.toMapAny(Struct.getprop(point, "alias"));
      if (alias != null) {
        Object ak = Struct.getprop(alias, key);
        if (ak instanceof String) {
          return (String) ak;
        }
      }
    }
    return "";
  }

  // The value the call or its entity gives a point's parameter, under its
  // name or the point's alias for it, else the client's default for a
  // declared one.
  @SuppressWarnings("unchecked")
  static Object paramValue(Context ctx, Map<String, Object> point, String key) {
    String akey = alias(point, key);

    Object val = Struct.getprop(ctx.reqmatch, key, null);

    if (val == null) {
      val = Struct.getprop(ctx.match, key, null);
    }

    if (val == null && !"".equals(akey)) {
      val = Struct.getprop(ctx.reqmatch, akey, null);
    }

    if (val == null) {
      val = Struct.getprop(ctx.reqdata, key, null);
    }

    if (val == null) {
      val = Struct.getprop(ctx.data, key, null);
    }

    if (val == null && !"".equals(akey)) {
      val = Struct.getprop(ctx.reqdata, akey, null);
      if (val == null) {
        val = Struct.getprop(ctx.data, akey, null);
      }
    }

    if (val == null && point != null) {
      Object pl = Struct.getpath(point, List.of("args", "params"));
      if (pl instanceof List) {
        for (Object pd : (List<Object>) pl) {
          if (key.equals(Struct.getprop(pd, "name", null))) {
            Object orig = Struct.getprop(pd, "orig", null);
            val = paramDefault(ctx, key, orig instanceof String ? (String) orig : null);
            break;
          }
        }
      }
    }

    return val;
  }

  // The client's params option for a parameter, under the model's name for
  // it, else the API's.
  static Object paramDefault(Context ctx, String name, String orig) {
    Object params = Struct.getprop(ctx.options, "params", null);

    Object val = Struct.getprop(params, name, null);

    if (val == null && orig != null && !orig.isEmpty()) {
      val = Struct.getprop(params, orig, null);
    }

    return val;
  }

  private static final Pattern PLACEHOLDER = Pattern.compile("\\{([^{}/]+)\\}");

  // A direct call's path parameters: the call's own, and the client's params
  // option for each other placeholder its path names.
  static Map<String, Object> directParams(Context ctx, String path, Map<String, Object> params) {
    Map<String, Object> out = params == null ? new LinkedHashMap<>() : new LinkedHashMap<>(params);

    Matcher found = PLACEHOLDER.matcher(path == null ? "" : path);
    while (found.find()) {
      String name = found.group(1);
      if (out.get(name) == null) {
        Object val = paramDefault(ctx, name, null);
        if (val != null) {
          out.put(name, val);
        }
      }
    }

    return out;
  }

  // One argument a point declares, with the name it travels under and the
  // value the call passes for it.
  record CallArg(String name, String wire, Object val) {}

  // The arguments a point declares in one location, query or header, each
  // with the name it travels under and the value this call passes in its
  // match or else its data. Unlike a path parameter, the entity's stored
  // match and data never supply one.
  @SuppressWarnings("unchecked")
  static List<CallArg> callArgs(Context ctx, String kind) {
    List<CallArg> out = new ArrayList<>();
    Object defs = ctx.point == null ? null : Struct.getpath(ctx.point, List.of("args", kind));
    if (defs instanceof List) {
      for (Object ad : (List<Object>) defs) {
        Object name = Struct.getprop(ad, "name", null);
        if (!(name instanceof String) || ((String) name).isEmpty()) {
          continue;
        }
        Object orig = Struct.getprop(ad, "orig", null);
        String wire = orig instanceof String && !((String) orig).isEmpty() ? (String) orig : (String) name;
        Object val = ctx.reqmatch == null ? null : Struct.getprop(ctx.reqmatch, name, null);
        if (val == null && ctx.reqdata != null) {
          val = Struct.getprop(ctx.reqdata, name, null);
        }
        out.add(new CallArg((String) name, wire, val));
      }
    }
    return out;
  }
}
