package JAVAPACKAGE.core;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/** One entry of a point's {@code args.params}, as the model declares it. */
public record ParamDef(String name, String orig, String type, String kind, boolean reqd, Object example) {

  /** A name alone, as a caller naming one parameter gives it. */
  public ParamDef(String name) {
    this(name, null, null, null, false, null);
  }

  /** One entry of a point's {@code args.params}; null for one that is not a map. */
  public static ParamDef of(Object entry) {
    Map<String, Object> m = Helpers.toMapAny(entry);
    if (m == null) {
      return null;
    }
    return new ParamDef(text(m.get("name")), text(m.get("orig")), text(m.get("type")),
        text(m.get("kind")), Boolean.TRUE.equals(m.get("reqd")), m.get("example"));
  }

  /** A point's {@code args.params} as records: the one place the map form becomes them. */
  public static List<ParamDef> list(Map<String, Object> point) {
    List<ParamDef> out = new ArrayList<>();
    Map<String, Object> args = point == null ? null : Helpers.toMapAny(point.get("args"));
    Object params = args == null ? null : args.get("params");
    if (params instanceof List<?> entries) {
      for (Object entry : entries) {
        ParamDef pd = of(entry);
        if (pd != null) {
          out.add(pd);
        }
      }
    }
    return out;
  }

  private static String text(Object v) {
    return v instanceof String s ? s : null;
  }
}
