package JAVAPACKAGE.utility;

import java.lang.reflect.Array;
import java.lang.reflect.RecordComponent;
import java.net.URI;
import java.net.URL;
import java.net.http.HttpHeaders;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.OffsetDateTime;
import java.time.OffsetTime;
import java.time.Year;
import java.time.ZoneId;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.time.temporal.TemporalAccessor;
import java.time.temporal.TemporalAmount;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Calendar;
import java.util.Collection;
import java.util.Currency;
import java.util.Date;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.OptionalDouble;
import java.util.OptionalInt;
import java.util.OptionalLong;
import java.util.UUID;
import java.util.stream.Collectors;

import JAVAPACKAGE.core.BinarySource;
import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.utility.struct.Struct;

/** The values of a call's own types as the ones JSON has, and what a raw request takes. */
@SuppressWarnings({"unchecked"})
public final class Plain {

  private Plain() {}

  /**
   * A value as the one JSON has for it: a date as ISO 8601 text, an enum or a
   * UUID as its text, an array or a set as a list, a record as a map of its
   * components. The same value where nothing in it changes, and one JSON has no
   * form for stays.
   */
  public static Object plain(Object val) {
    return plainIn(val, new IdentityHashMap<>());
  }

  // The forms hold each value the walk has reached: itself, until its form is
  // known, so that one that holds itself ends the walk.
  private static Object plainIn(Object val, Map<Object, Object> forms) {
    if (val == null || val instanceof String || val instanceof Number || val instanceof Boolean
        || val instanceof BinarySource) {
      return val;
    }
    if (!forms.containsKey(val)) {
      forms.put(val, val);
      forms.put(val, formOf(val, forms));
    }
    return forms.get(val);
  }

  private static Object formOf(Object val, Map<Object, Object> forms) {
    String text = textOf(val);
    if (text != null) {
      return text;
    }
    if (val instanceof Map<?, ?> map) {
      return plainMap(map, forms);
    }
    if (val instanceof List<?> list) {
      return plainList(list, forms);
    }
    if (val instanceof Collection<?> items) {
      return plainList(new ArrayList<>(items), forms);
    }
    if (val.getClass().isArray() && !(val instanceof byte[])) {
      List<Object> items = new ArrayList<>(Array.getLength(val));
      for (int i = 0; i < Array.getLength(val); i++) {
        items.add(Array.get(val, i));
      }
      return plainList(items, forms);
    }
    if (val instanceof Entity entity) {
      return plainIn(entity.data(), forms);
    }
    if (val instanceof Record rec) {
      Map<String, Object> parts = components(rec);
      return parts == null ? rec : plainMap(parts, forms);
    }
    return given(val, forms);
  }

  private static Object given(Object val, Map<Object, Object> forms) {
    if (val instanceof Year year) {
      return year.getValue();
    }
    if (val instanceof Optional<?> one) {
      return plainIn(one.orElse(null), forms);
    }
    if (val instanceof OptionalInt one) {
      return one.isPresent() ? one.getAsInt() : null;
    }
    if (val instanceof OptionalLong one) {
      return one.isPresent() ? one.getAsLong() : null;
    }
    if (val instanceof OptionalDouble one) {
      return one.isPresent() ? one.getAsDouble() : null;
    }
    return val;
  }

  private static Object plainMap(Map<?, ?> map, Map<Object, Object> forms) {
    boolean named = map.keySet().stream().allMatch((key) -> key == null || key instanceof String);
    Map<String, Object> out = named ? null : new LinkedHashMap<>();
    for (Map.Entry<?, ?> e : map.entrySet()) {
      Object item = plainIn(e.getValue(), forms);
      if (out == null && item != e.getValue()) {
        out = new LinkedHashMap<>((Map<String, Object>) map);
      }
      if (out != null) {
        out.put(nameOf(e.getKey()), item);
      }
    }
    return out == null ? map : out;
  }

  private static Object plainList(List<?> list, Map<Object, Object> forms) {
    List<Object> out = null;
    int i = 0;
    for (Object given : list) {
      Object item = plainIn(given, forms);
      if (item != given) {
        out = out == null ? new ArrayList<>(list) : out;
        out.set(i, item);
      }
      i++;
    }
    return out == null ? list : out;
  }

  private static String nameOf(Object key) {
    return key instanceof String name ? name : String.valueOf(plain(key));
  }

  // Null where the value has no text form of its own.
  private static String textOf(Object val) {
    if (val instanceof CharSequence || val instanceof Character || val instanceof Enum
        || val instanceof UUID || val instanceof URI || val instanceof URL
        || val instanceof Currency) {
      return val.toString();
    }
    if (val instanceof char[] chars) {
      return new String(chars);
    }
    return dateText(val);
  }

  // The toString of a time leaves out seconds that are zero, and that of a
  // zoned one adds the zone's name.
  private static String dateText(Object val) {
    if (val instanceof LocalTime time) {
      return time.format(DateTimeFormatter.ISO_LOCAL_TIME);
    }
    if (val instanceof LocalDateTime time) {
      return time.format(DateTimeFormatter.ISO_LOCAL_DATE_TIME);
    }
    if (val instanceof OffsetTime time) {
      return time.format(DateTimeFormatter.ISO_OFFSET_TIME);
    }
    if (val instanceof OffsetDateTime time) {
      return time.format(DateTimeFormatter.ISO_OFFSET_DATE_TIME);
    }
    if (val instanceof ZonedDateTime time) {
      return time.format(DateTimeFormatter.ISO_OFFSET_DATE_TIME);
    }
    if (val instanceof Calendar time) {
      return dateText(OffsetDateTime.ofInstant(time.toInstant(), time.getTimeZone().toZoneId()));
    }
    if (val instanceof Date time) {
      return instantText(time);
    }
    boolean text = val instanceof TemporalAccessor || val instanceof TemporalAmount || val instanceof ZoneId;
    return text && !(val instanceof Year) ? val.toString() : null;
  }

  // java.sql's Date and Time have no instant, and an ISO text of their own.
  private static String instantText(Date time) {
    try {
      return time.toInstant().toString();
    }
    catch (UnsupportedOperationException err) {
      return time.toString();
    }
  }

  // Null where the components can't be read from here, as in a closed module.
  private static Map<String, Object> components(Record rec) {
    Map<String, Object> out = new LinkedHashMap<>();
    try {
      for (RecordComponent part : rec.getClass().getRecordComponents()) {
        part.getAccessor().setAccessible(true);
        out.put(part.getName(), part.getAccessor().invoke(rec));
      }
      return out;
    }
    catch (ReflectiveOperationException | RuntimeException err) {
      return null;
    }
  }

  /** Names with their values, from any map or a list of pairs. Null for anything else. */
  public static Map<String, Object> nameMap(Object val) {
    if (val instanceof HttpHeaders headers) {
      Map<String, Object> out = new LinkedHashMap<>();
      headers.map().forEach((name, vals) -> out.put(name, String.join(", ", vals)));
      return out;
    }
    if (!(val instanceof Collection || val instanceof Object[])) {
      return plain(val) instanceof Map<?, ?> map ? (Map<String, Object>) map : null;
    }

    Map<String, List<Object>> found = new LinkedHashMap<>();
    for (Object pair : val instanceof Object[] items ? Arrays.asList(items) : (Collection<?>) val) {
      Object two = pair instanceof Map.Entry<?, ?> e ? Arrays.asList(e.getKey(), e.getValue()) : plain(pair);
      if (!(two instanceof List<?> parts) || 2 != parts.size()) {
        return null;
      }
      found.computeIfAbsent(nameOf(parts.get(0)), (name) -> new ArrayList<>()).add(plain(parts.get(1)));
    }
    Map<String, Object> out = new LinkedHashMap<>();
    found.forEach((name, vals) -> out.put(name, 1 == vals.size() ? vals.get(0) : vals));
    return out;
  }

  /**
   * The names and values of a call's own headers, each value as the text that
   * goes out. A null stays, since it drops the client's header of its name.
   */
  public static Map<String, Object> headerMap(Object val) {
    Map<String, Object> map = nameMap(val);
    if (map == null) {
      return null;
    }
    Map<String, Object> out = new LinkedHashMap<>();
    map.forEach((name, item) -> out.put(name, item == null ? null : headerText(name, item)));
    return out;
  }

  public static String headerText(String name, Object val) {
    return MakeUrl.simpleItems(val).stream().map(Plain::wireText)
        .collect(Collectors.joining("cookie".equalsIgnoreCase(name) ? "; " : ","));
  }

  /** The text that goes out. Struct's own takes a number through a double. */
  public static String wireText(Object val) {
    double num = val instanceof Number n ? Math.abs(n.doubleValue()) : 0;
    return 1e15 <= num && num <= Double.MAX_VALUE ? Struct.jsonify(val) : Struct.stringify(val);
  }

  /**
   * A raw request's arguments as the pipeline reads them: its headers, query
   * and params as maps, and its path and method as text. The path takes a query
   * given as text.
   *
   * @throws IllegalArgumentException naming an argument that is none of these
   */
  public static Map<String, Object> directArgs(Map<String, Object> given) {
    Map<String, Object> out = new LinkedHashMap<>(given == null ? Map.of() : given);
    Object query = textual(out.get("query"));
    String path = out.get("path") == null ? "" : String.valueOf(textual(out.get("path")));
    out.put("path", query instanceof String text ? withQuery(path, text.replaceFirst("^[?&]", "")) : path);
    if (query instanceof String) {
      out.remove("query");
    }
    Object method = out.get("method");
    if (method != null) {
      out.put("method", String.valueOf(textual(method)));
    }

    for (String name : List.of("headers", "query", "params")) {
      Object held = out.get(name);
      Map<String, Object> names = held == null ? null : nameMap(held);
      if (held != null && names == null) {
        throw new IllegalArgumentException("raw request: \"" + name
            + "\" takes names with their values, got " + held.getClass().getTypeName());
      }
      if (held != null) {
        out.put(name, names);
      }
    }
    return out;
  }

  private static Object textual(Object val) {
    String text = val == null ? null : textOf(val);
    return text == null ? val : text;
  }

  private static String withQuery(String path, String text) {
    if (text.isEmpty()) {
      return path;
    }
    String[] parts = MakeUrl.partUrl(path);
    String join = parts[1].isEmpty() ? "?" : parts[1].endsWith("?") || parts[1].endsWith("&") ? "" : "&";
    return parts[0] + parts[1] + join + text + parts[2];
  }

  /** Whether a plain value is of one of JSON's own types. */
  static boolean hasForm(Object val) {
    return val == null || val instanceof String || val instanceof Number || val instanceof Boolean
        || val instanceof Map || val instanceof List;
  }

  static String formless(Object val, String at, boolean loop) {
    return "request body: the value" + (at.isEmpty() ? "" : " of \"" + at + "\"") + " has no JSON form ("
        + (loop ? "a circular reference" : val.getClass().getTypeName()) + ")";
  }

  /**
   * A plain body's JSON text.
   *
   * @throws IllegalArgumentException naming the first value JSON has no form for
   */
  static String jsonBody(Object body) {
    refuseFormless(body, "", null);
    return Struct.jsonify(body, Map.of("indent", 0));
  }

  // The values a walk is inside, innermost first: one met again holds itself.
  private record Above(Object val, Above above) {

    static boolean holds(Above within, Object val) {
      for (Above at = within; at != null; at = at.above()) {
        if (at.val() == val) {
          return true;
        }
      }
      return false;
    }
  }

  private static void refuseFormless(Object val, String at, Above above) {
    if (val == null || val instanceof String || val instanceof Number || val instanceof Boolean) {
      return;
    }
    boolean loop = Above.holds(above, val);
    if (loop || !(val instanceof Map || val instanceof List)) {
      throw new IllegalArgumentException(formless(val, at, loop));
    }

    Above within = new Above(val, above);
    String start = at.isEmpty() ? "" : at + ".";
    if (val instanceof Map<?, ?> map) {
      map.forEach((name, item) -> refuseFormless(item, start + name, within));
      return;
    }
    int i = 0;
    for (Object item : (List<?>) val) {
      refuseFormless(item, start + i++, within);
    }
  }
}
