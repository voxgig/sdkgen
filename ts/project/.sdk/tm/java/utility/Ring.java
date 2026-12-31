package JAVAPACKAGE.utility;

import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;

/** Where a value that a program gives holds itself. */
public final class Ring {

  private Ring() {}

  /** The dotted place where a value first meets one that holds it. Null where none does. */
  public static String at(Object val) {
    return find(val, new IdentityHashMap<>());
  }

  // The values a walk has met: true while it is within one, false from then on.
  private static String find(Object val, Map<Object, Boolean> met) {
    if (val == Plain.Loop.LOOP || Boolean.TRUE.equals(met.get(val))) {
      return "";
    }
    if (met.containsKey(val) || !(val instanceof Map || val instanceof List)) {
      return null;
    }
    met.put(val, true);
    for (Map.Entry<String, Object> item : Plain.itemsOf(val).entrySet()) {
      String at = find(item.getValue(), met);
      if (at != null) {
        return at.isEmpty() ? item.getKey() : item.getKey() + "." + at;
      }
    }
    met.put(val, false);
    return null;
  }
}
