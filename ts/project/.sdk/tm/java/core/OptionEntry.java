package JAVAPACKAGE.core;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * One option of the table make-options builds: its slot, the path a caller
 * sets it at, the earlier paths a caller is refused at, and its flags.
 */
// `default` is a Java keyword, so the default is dflt.
public record OptionEntry(int slot, String path, String home, List<String> was, boolean active,
    boolean required, boolean secret, String retired, String unused, Object dflt, Object example,
    Earlier earlier, String feature, String key) {

  /** A form the option took before: a value of kind from at at is refused with code. */
  public record Earlier(String at, String from, String code, String text) {}

  /** An entry as the generated schema carries it. */
  public static OptionEntry of(Object entry) {
    Map<String, Object> m = Helpers.toMapAny(entry);
    if (m == null) {
      return null;
    }
    List<String> was = new ArrayList<>();
    if (m.get("was") instanceof List<?> paths) {
      for (Object path : paths) {
        if (path instanceof String s) {
          was.add(s);
        }
      }
    }
    return new OptionEntry(m.get("slot") instanceof Number n ? n.intValue() : -1,
        text(m.get("path")), text(m.get("home")), List.copyOf(was),
        Boolean.TRUE.equals(m.get("active")), Boolean.TRUE.equals(m.get("required")),
        Boolean.TRUE.equals(m.get("secret")), text(m.get("retired")), text(m.get("unused")),
        m.get("default"), m.get("example"),
        earlier(Helpers.toMapAny(m.get("earlier"))), text(m.get("feature")), text(m.get("key")));
  }

  private static Earlier earlier(Map<String, Object> m) {
    return m == null ? null
        : new Earlier(text(m.get("at")), text(m.get("from")), text(m.get("code")), text(m.get("text")));
  }

  private static String text(Object v) {
    return v instanceof String s ? s : null;
  }
}
