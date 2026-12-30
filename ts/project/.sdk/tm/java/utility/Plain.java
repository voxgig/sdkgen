package JAVAPACKAGE.utility;

import java.lang.reflect.Array;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.lang.reflect.RecordComponent;
import java.math.BigDecimal;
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
import java.util.Collections;
import java.util.Currency;
import java.util.Date;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.OptionalDouble;
import java.util.OptionalInt;
import java.util.OptionalLong;
import java.util.UUID;
import java.util.function.UnaryOperator;
import java.util.stream.Collectors;

import JAVAPACKAGE.core.BinarySource;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.utility.struct.Struct;

/** The values of a call's own types as the ones JSON has, and what a raw request takes. */
@SuppressWarnings({"unchecked"})
public final class Plain {

  private Plain() {}

  /** Stands where a value holds itself, so that no later walk runs on and on. */
  enum Loop {
    LOOP;

    @Override
    public String toString() {
      return "a circular reference";
    }
  }

  // One reading of a value. The forms hold what it has reached: a loop until a
  // form is known, and from then on where that form holds a loop, so what a
  // walk gives never outgrows what it was given.
  private static final class Walk {
    final Map<Object, Object> forms = new IdentityHashMap<>();
    // What a value with a text of its own becomes. Null for what it holds.
    final UnaryOperator<Object> own;
    final Object root;
    int loops;
    boolean formless;

    Walk(UnaryOperator<Object> own, Object root) {
      this.own = own;
      this.root = root;
      forms.put(Loop.LOOP, Loop.LOOP);
    }

    // JSON has no form for this one, which stays.
    Object leave(Object val) {
      formless = true;
      return val;
    }
  }

  /**
   * A value as the one JSON has for it: a date as ISO 8601 text, an enum or a
   * UUID as its text, an array or a set as a list, a record as a map of its
   * components. The same value where nothing in it changes, and one JSON has no
   * form for stays. So does a record with a text of its own, which a URL and a
   * header send. In a body it is its components.
   */
  public static Object plain(Object val) {
    return plainIn(val, new Walk(UnaryOperator.identity(), null));
  }

  /** The same for a whole match or record, which is read for its names. */
  public static Object plainRecord(Object val) {
    return plainIn(val, new Walk(UnaryOperator.identity(), val));
  }

  /** A value as the server that gets it in a URL reads it. */
  public static Object sentForm(Object val) {
    return plainIn(val, new Walk(Object::toString, null));
  }

  public static Object bodyForm(Object val) {
    return plainIn(val, new Walk(null, null));
  }

  private static Object plainIn(Object val, Walk walk) {
    if (settled(val)) {
      return val;
    }
    if (walk.forms.containsKey(val)) {
      Object met = walk.forms.get(val);
      if (met == Loop.LOOP) {
        walk.loops++;
        walk.formless = true;
      }
      return met;
    }
    walk.forms.put(val, Loop.LOOP);
    int before = walk.loops;
    Object form = formOf(val, walk);
    if (before == walk.loops) {
      walk.forms.put(val, form);
    }
    return form;
  }

  // Whether JSON has a value as it is: a scalar, or a few levels of maps and
  // lists of them. Most of a body is that, so a walk does not remember one.
  static boolean settled(Object val) {
    return settled(val, 4);
  }

  private static boolean settled(Object val, int levels) {
    if (isScalar(val)) {
      return true;
    }
    if (0 < levels && val instanceof Map<?, ?> map) {
      for (Map.Entry<?, ?> e : map.entrySet()) {
        if (!(e.getKey() instanceof String) || !settled(e.getValue(), levels - 1)) {
          return false;
        }
      }
      return true;
    }
    if (0 < levels && val instanceof List<?> list) {
      for (Object item : list) {
        if (!settled(item, levels - 1)) {
          return false;
        }
      }
      return true;
    }
    return false;
  }

  private static boolean isScalar(Object val) {
    return val == null || val instanceof String || val instanceof Number || val instanceof Boolean;
  }

  private static Object formOf(Object val, Walk walk) {
    String text = textOf(val);
    if (text != null) {
      return text;
    }
    if (val instanceof Map<?, ?> map) {
      return plainMap(map, walk);
    }
    if (val instanceof List<?> list) {
      return plainList(list, walk);
    }
    if (val instanceof Collection<?> items) {
      return plainList(new ArrayList<>(items), walk);
    }
    if (val.getClass().isArray() && !(val instanceof byte[])) {
      List<Object> items = new ArrayList<>(Array.getLength(val));
      for (int i = 0; i < Array.getLength(val); i++) {
        items.add(Array.get(val, i));
      }
      return plainList(items, walk);
    }
    if (val instanceof Entity entity) {
      return plainIn(entity.data(), walk);
    }
    boolean own = walk.own != null && val != walk.root && hasText(val);
    Map<String, Object> parts = !own && val instanceof Record rec ? components(rec) : null;
    return parts == null ? given(val, walk, own) : plainMap(parts, walk);
  }

  // The toString that Object has says nothing of the value, and the one the
  // compiler gives a record, which is final, names its components.
  private static boolean hasText(Object val) {
    if (Binary.isBytes(val) || Binary.isStream(val) || val instanceof BinarySourceBase) {
      return false;
    }
    try {
      Method text = val.getClass().getMethod("toString");
      return text.getDeclaringClass() != Object.class
          && !(val instanceof Record && Modifier.isFinal(text.getModifiers()));
    }
    catch (NoSuchMethodException err) {
      return false;
    }
  }

  private static Object given(Object val, Walk walk, boolean own) {
    if (val instanceof Year year) {
      return year.getValue();
    }
    if (val instanceof Optional<?> one) {
      return plainIn(one.orElse(null), walk);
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
    return own ? walk.own.apply(val) : walk.leave(val);
  }

  private static Object plainMap(Map<?, ?> map, Walk walk) {
    Map<String, Object> out = isNamed(map) ? null : new LinkedHashMap<>();
    for (Map.Entry<?, ?> e : map.entrySet()) {
      Object item = plainIn(e.getValue(), walk);
      if (out == null && item != e.getValue()) {
        out = new LinkedHashMap<>((Map<String, Object>) map);
      }
      if (out != null) {
        out.put(nameOf(e.getKey()), item);
      }
    }
    return out == null ? map : out;
  }

  private static boolean isNamed(Map<?, ?> map) {
    for (Object key : map.keySet()) {
      if (key != null && !(key instanceof String)) {
        return false;
      }
    }
    return true;
  }

  private static Object plainList(List<?> list, Walk walk) {
    List<Object> out = null;
    int i = 0;
    for (Object given : list) {
      Object item = plainIn(given, walk);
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
      return plainRecord(val) instanceof Map<?, ?> map ? (Map<String, Object>) map : null;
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
   * goes out. A null stays, since it drops the client's header of its name, and
   * so does a value without a text, for the call to refuse.
   */
  public static Map<String, Object> headerMap(Object val) {
    Map<String, Object> map = nameMap(val);
    if (map == null) {
      return null;
    }
    Map<String, Object> out = new LinkedHashMap<>();
    map.forEach((name, item) ->
        out.put(name, item == null || textless(item, name, false) != null ? item : headerText(name, item)));
    return out;
  }

  public static String headerText(String name, Object val) {
    return MakeUrl.simpleItems(val).stream().map(Plain::wireText)
        .collect(Collectors.joining("cookie".equalsIgnoreCase(name) ? "; " : ","));
  }

  /** The text that goes out: a value's own, or the JSON text of a list or a map. */
  public static String wireText(Object val) {
    if (val instanceof Number num) {
      return numberText(num);
    }
    if (!(val instanceof Map || val instanceof List)) {
      return Struct.stringify(val);
    }
    Walk walk = new Walk(null, null);
    Object form = plainIn(val, walk);
    return walk.formless ? "" : Struct.jsonify(form, Map.of("indent", 0));
  }

  /** A number as JavaScript writes it: an exponent only below 0.000001 and from 1e21 on. */
  static String numberText(Number num) {
    String text = num.toString();
    if (num instanceof BigDecimal dec) {
      int point = dec.precision() - dec.scale();
      return 0 == dec.signum() || -6 < point && point <= 21 ? dec.toPlainString() : text.toLowerCase(Locale.ROOT);
    }
    double val = num instanceof Float ? Double.parseDouble(text) : num.doubleValue();
    return text.matches("-?[0-9]+") || !Double.isFinite(val) ? text : Struct.jsonify(val);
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

  static String formless(Object val, String at) {
    return "request body: the value" + (at.isEmpty() ? "" : " of \"" + at + "\"") + " has no JSON form ("
        + kindOf(val) + ")";
  }

  private static String kindOf(Object val) {
    return val == Loop.LOOP ? val.toString() : val.getClass().getTypeName();
  }

  /**
   * What of an argument a path, a query, a header or a cookie has no text for,
   * in the words of the call's refusal. Null where it has one for all of it. An
   * item goes out by its own text, what is deeper as JSON. In a deepObject's
   * map, so does an item of a flat list.
   */
  static String textless(Object given, String name, boolean deep) {
    Object val = plain(given);
    if (!(val instanceof Map || val instanceof List)) {
      return textlessItem(val, name);
    }
    for (Map.Entry<String, Object> item : itemsOf(val).entrySet()) {
      String at = name + "." + item.getKey();
      Object held = item.getValue();
      String found = deep && val instanceof Map && isFlat(held) ? textless(held, at, false) : textlessItem(held, at);
      if (found != null) {
        return found;
      }
    }
    return null;
  }

  /** Whether a value is a list that holds no list or map. */
  static boolean isFlat(Object val) {
    return val instanceof List<?> list && list.stream().noneMatch((item) -> item instanceof Map || item instanceof List);
  }

  private static String textlessItem(Object val, String at) {
    if (val != Loop.LOOP && !hasForm(val) && hasText(val)) {
      return null;
    }
    Map.Entry<String, Object> found = firstFormless(bodyForm(val), at);
    return found == null ? null
        : "the value of \"" + found.getKey() + "\" has no text (" + kindOf(found.getValue()) + ")";
  }

  // The items of a list or a map, by the names or the positions they have in it.
  private static Map<String, Object> itemsOf(Object val) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (val instanceof Map<?, ?> map) {
      map.forEach((name, item) -> out.put(String.valueOf(name), item));
    }
    else if (val instanceof List<?> list) {
      list.forEach((item) -> out.put(String.valueOf(out.size()), item));
    }
    return out;
  }

  // The first value that JSON has no form for, by its place.
  private static Map.Entry<String, Object> firstFormless(Object val, String at) {
    if (!hasForm(val)) {
      return Map.entry(at, val);
    }
    for (Map.Entry<String, Object> item : itemsOf(val).entrySet()) {
      Map.Entry<String, Object> found =
          firstFormless(item.getValue(), at.isEmpty() ? item.getKey() : at + "." + item.getKey());
      if (found != null) {
        return found;
      }
    }
    return null;
  }

  /**
   * A body's JSON text, or a value that JSON has no form for as a whole, which
   * is the transport's to send where the body is not declared to be JSON.
   *
   * @throws IllegalArgumentException naming the first value JSON has no form for
   */
  static Object jsonBody(Object body, boolean declared) {
    Walk walk = new Walk(null, null);
    Object val = plainIn(body, walk);
    if (walk.formless) {
      if (!declared && !hasForm(val) && !(val instanceof BinarySource)) {
        return val;
      }
      refuseFormless(val, "");
    }
    return Struct.jsonify(val, Map.of("indent", 0));
  }

  private static boolean hasForm(Object val) {
    return isScalar(val) || val instanceof Map || val instanceof List;
  }

  private static void refuseFormless(Object val, String at) {
    Map.Entry<String, Object> found = firstFormless(val, at);
    if (found != null) {
      throw new IllegalArgumentException(formless(found.getValue(), found.getKey()));
    }
  }

  /**
   * The fields of a form or a multipart body, or its files, as the values JSON
   * has. A file may hold a stream, which is its encoder's to refuse or to send.
   *
   * @throws IllegalArgumentException naming the first value JSON has no form for
   */
  static Map<String, Object> formFields(Object given, boolean files) {
    Map<String, Object> fields = Helpers.toMapAny(bodyForm(given));
    if (fields == null) {
      return new LinkedHashMap<>();
    }
    for (Map.Entry<String, Object> field : fields.entrySet()) {
      Object val = field.getValue();
      Map<String, Object> items = val instanceof List ? itemsOf(val) : Collections.singletonMap("", val);
      for (Map.Entry<String, Object> item : items.entrySet()) {
        Object one = item.getValue();
        if (!Binary.isBytes(one) && !(one instanceof BinarySourceBase) && !(files && Binary.isStream(one))) {
          refuseFormless(one, field.getKey() + (val instanceof List ? "." + item.getKey() : ""));
        }
      }
    }
    return fields;
  }
}
