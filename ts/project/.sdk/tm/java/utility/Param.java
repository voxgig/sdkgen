package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeSet;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.ParamDef;
import JAVAPACKAGE.utility.struct.Struct;

public final class Param {

  private Param() {}

  static Object param(Context ctx, ParamDef paramdef) {
    String key = paramdef.name() == null ? "" : paramdef.name();

    String akey = alias(ctx.point, key);
    if (ctx.spec != null && !"".equals(akey)
        && Struct.getprop(ctx.reqmatch, key, null) == null
        && Struct.getprop(ctx.match, key, null) == null) {
      ctx.spec.alias.put(akey, key);
    }

    return paramValue(ctx, ctx.point, key);
  }

  // The name a point gives a parameter in the call, if it renames it.
  static String alias(Map<String, Object> point, String key) {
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
  public static Object paramValue(Context ctx, Map<String, Object> point, String key) {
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

    if (val == null) {
      for (ParamDef pd : ParamDef.list(point)) {
        if (key.equals(pd.name())) {
          val = paramDefault(ctx, key, pd.orig());
          break;
        }
      }
    }

    return val;
  }

  // The client's params option for a parameter, under the model's name for
  // it, else the API's.
  static Object paramDefault(Context ctx, String name, String orig) {
    Object params = Option.option(ctx, Option.OPTION.get("params"));

    Object val = Struct.getprop(params, name, null);

    if (val == null && orig != null && !orig.isEmpty()) {
      val = Struct.getprop(params, orig, null);
    }

    return val;
  }

  // A model-names table beside the config it came from.
  private record ModelNames(Map<String, Object> config, Map<String, List<String>> names) {}

  private static volatile ModelNames modelNamesLast;

  // The model's names for each name the API gives a path parameter, sorted,
  // from every point the config declares. Derived once per config.
  @SuppressWarnings("unchecked")
  static Map<String, List<String>> modelNames(Map<String, Object> config) {
    ModelNames last = modelNamesLast;
    if (config != null && last != null && last.config() == config) {
      return last.names();
    }

    Map<String, TreeSet<String>> found = new HashMap<>();
    Object entities = Struct.getprop(config, "entity", null);
    for (Object entity : entities instanceof Map ? ((Map<String, Object>) entities).values() : List.of()) {
      Object ops = Struct.getprop(entity, "op", null);
      for (Object op : ops instanceof Map ? ((Map<String, Object>) ops).values() : List.of()) {
        Object points = Struct.getprop(op, "points", null);
        for (Object point : points instanceof List ? (List<Object>) points : List.of()) {
          for (ParamDef pd : ParamDef.list(Helpers.toMapAny(point))) {
            if (pd.name() != null && !pd.name().isEmpty() && pd.orig() != null && !pd.orig().isEmpty()) {
              found.computeIfAbsent(pd.orig(), k -> new TreeSet<>()).add(pd.name());
            }
          }
        }
      }
    }

    Map<String, List<String>> names = new HashMap<>();
    found.forEach((orig, named) -> names.put(orig, List.copyOf(named)));
    modelNamesLast = new ModelNames(config, Map.copyOf(names));
    return names;
  }

  // The client's params option for a placeholder of a direct call's path,
  // which has no point to name its parameter: under the first model name the
  // API's name stands for, in sorted order, that the option holds, else the
  // API's.
  private static Object directDefault(Context ctx, String name) {
    for (String model : modelNames(ctx.config).getOrDefault(name, List.of())) {
      Object val = paramDefault(ctx, model, null);
      if (val != null) {
        return val;
      }
    }
    return paramDefault(ctx, name, null);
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
        Object val = directDefault(ctx, name);
        if (val != null) {
          out.put(name, val);
        }
      }
    }

    return out;
  }

  // One argument a point declares, with the name it travels under and the
  // value the call passes for it.
  public record CallArg(String name, String wire, Object val) {}

  // The arguments a point declares in one location, query or header, each
  // with the name it travels under and the value this call passes in its
  // match or else its data. Unlike a path parameter, the entity's stored
  // match and data never supply one.
  @SuppressWarnings("unchecked")
  public static List<CallArg> callArgs(Context ctx, String kind) {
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
