package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeSet;
import java.util.function.Predicate;
import java.util.regex.Pattern;
import java.util.stream.Stream;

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
      val = Plain.plain(Struct.getprop(ctx.match, key, null));
    }

    if (val == null && !"".equals(akey)) {
      val = Struct.getprop(ctx.reqmatch, akey, null);
    }

    if (val == null) {
      val = Struct.getprop(ctx.reqdata, key, null);
    }

    if (val == null) {
      val = Plain.plain(Struct.getprop(ctx.data, key, null));
    }

    if (val == null && !"".equals(akey)) {
      val = Struct.getprop(ctx.reqdata, akey, null);
      if (val == null) {
        val = Plain.plain(Struct.getprop(ctx.data, akey, null));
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

  // The name a call gives an argument: the model's, unless only the other is given.
  static String givenName(Context ctx, String name, String other) {
    Predicate<String> gives = (key) -> Stream.of(ctx.reqmatch, ctx.reqdata, ctx.match, ctx.data)
        .anyMatch((held) -> Struct.getprop(held, key, null) != null);
    return !other.isEmpty() && !gives.test(name) && gives.test(other) ? other : name;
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

  // The names of the {name} placeholders in a text, in order.
  public static List<String> pathNames(Object text) {
    return PLACEHOLDER.matcher(text == null ? "" : String.valueOf(text)).results()
        .map((found) -> found.group(1)).toList();
  }

  // A direct call's path parameters: the call's own, and the client's params
  // option for each other placeholder its path names.
  static Map<String, Object> directParams(Context ctx, String path, Map<String, Object> params) {
    Map<String, Object> out = params == null ? new LinkedHashMap<>() : new LinkedHashMap<>(params);

    for (String name : pathNames(path)) {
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
  record CallArg(String name, String wire, Object val, boolean held) {}

  // The arguments a point declares in one location, query or header, each
  // with the name it travels under and the value this call passes in its
  // match or else its data. The entity's stored match gives one only to a
  // call through a binary handle, which takes none of its own; no stored data
  // gives one.
  static List<CallArg> callArgs(Context ctx, String kind) {
    List<CallArg> out = new ArrayList<>();
    for (Object ad : declaredArgs(ctx.point, kind)) {
      String name = argText(ad, "name");
      if (name == null) {
        continue;
      }
      String orig = argText(ad, "orig");
      Object own = Struct.getprop(ctx.reqmatch, name, null);
      if (own == null) {
        own = Struct.getprop(ctx.reqdata, name, null);
      }
      Object val = Plain.plain(own == null ? heldArg(ctx, ctx.point, ad) : own);
      out.add(new CallArg(name, orig == null ? name : orig, val, own == null && val != null));
    }
    return out;
  }

  @SuppressWarnings("unchecked")
  public static List<Object> declaredArgs(Map<String, Object> point, String kind) {
    Object declared = point == null ? null : Struct.getpath(point, List.of("args", kind));
    return declared instanceof List ? (List<Object>) declared : List.of();
  }

  /** The query parameter of a name: the one sent under it, else the one the model calls so. */
  static Object queryArg(Map<String, Object> point, String name) {
    for (String field : List.of("orig", "name")) {
      for (Object arg : declaredArgs(point, "query")) {
        if (name.equals(argText(arg, field))) {
          return arg;
        }
      }
    }
    return null;
  }

  private static String argText(Object arg, String key) {
    return Struct.getprop(arg, key, null) instanceof String text && !text.isEmpty() ? text : null;
  }

  /** Whether a binary handle, or an upload session, makes the call. */
  public static boolean throughHandle(Context ctx) {
    return ctx.ctrl != null && ctx.ctrl.transfer != null;
  }

  // What the entity's match holds for an argument of a call through a handle,
  // by its name or the name it is sent by, unless that is another argument's
  // name.
  private static Object heldArg(Context ctx, Map<String, Object> point, Object arg) {
    if (!throughHandle(ctx)) {
      return null;
    }
    String orig = argText(arg, "orig");
    Object val = Struct.getprop(ctx.match, argText(arg, "name"), null);
    if (val != null || orig == null) {
      return val;
    }
    for (String kind : List.of("params", "query", "header", "cookie")) {
      if (declaredArgs(point, kind).stream().anyMatch((one) -> orig.equals(argText(one, "name")))) {
        return null;
      }
    }
    return Struct.getprop(ctx.match, orig, null);
  }

  /** That or, for a query argument, what the client's params option gives. */
  public static Object handleArg(Context ctx, Map<String, Object> point, String kind, Object arg) {
    Object held = heldArg(ctx, point, arg);
    return held == null && "query".equals(kind) && throughHandle(ctx)
        ? paramDefault(ctx, argText(arg, "name"), argText(arg, "orig")) : held;
  }
}
