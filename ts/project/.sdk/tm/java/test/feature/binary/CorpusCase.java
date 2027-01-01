package JAVAPACKAGE.sdktest;

// What a shared case of the binary feature writes as data, and how what is sent
// differs from it.

import java.io.PrintWriter;
import java.io.StringWriter;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.TreeSet;
import java.util.function.BiFunction;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
final class CorpusCase {

  private CorpusCase() {}

  // A request as the transport of a case has it.
  record Got(String url, String method, Map<String, Object> headers, byte[] body) {}

  static final Map<String, Object> ORIGIN = Map.of("api", "https://api.example.test",
      "far", "https://files.example.test", "other", "https://other.example.test");

  // What stands for a value that a case says nothing of.
  static final Object UNSAID = new Object();

  private static final byte[] BLOCK = block();

  private static final Pattern WORD = Pattern.compile("#([A-Z]+)(\\d?)");

  private static final Pattern RESPONSE = Pattern.compile("^`(body.*)`$");

  private static byte[] block() {
    byte[] out = new byte[65536];
    for (int i = 0; i < out.length; i++) {
      out[i] = (byte) (i * 7 + (i >> 8));
    }
    return out;
  }

  static Map<String, Object> map(Object... pairs) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < pairs.length; i += 2) {
      out.put(String.valueOf(pairs[i]), pairs[i + 1]);
    }
    return out;
  }

  static Map<String, Object> merged(Object... maps) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (Object one : maps) {
      out.putAll(one instanceof Map ? (Map<String, Object>) one : Map.of());
    }
    return out;
  }

  static List<Object> list(Object node) {
    return node instanceof List ? (List<Object>) node : List.of();
  }

  static long count(Object said) {
    return said instanceof Number ? ((Number) said).longValue() : 0;
  }

  // Each link's own signature, a secret by its length.
  static String signature(int n) {
    return "Zq8tLmW2xYb4Rk0c" + n;
  }

  private static Object timeAs(String as, long at) {
    BiFunction<String, Long, String> text = (pattern, ms) -> DateTimeFormatter
        .ofPattern(pattern, Locale.US).withZone(ZoneOffset.UTC).format(Instant.ofEpochMilli(ms));
    return switch (as) {
      case "iso" -> text.apply("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'", at);
      case "seconds" -> at / 1000;
      case "millis" -> at;
      case "local" -> text.apply("uuuu-MM-dd'T'HH:mm:ss", at);
      case "offset" -> text.apply("uuuu-MM-dd'T'HH:mm:ss'+02:00'", at + 7200000);
      case "http" -> text.apply("EEE, dd MMM uuuu HH:mm:ss 'GMT'", at);
      default -> throw new IllegalArgumentException("no such form of a time: " + as);
    };
  }

  // A case with each word replaced, as `#SIG1` by the signature of the first link, and
  // `{ in: 60 }` by a time so many seconds from `now`.
  static Object filledIn(Object node, long now, BiFunction<String, Integer, String> wordOf) {
    if (node instanceof String) {
      return WORD.matcher((String) node).replaceAll((found) -> {
        int n = found.group(2).isEmpty() ? 0 : Integer.parseInt(found.group(2));
        String word = "SIG".equals(found.group(1)) ? signature(n) : wordOf.apply(found.group(1), n);
        return Matcher.quoteReplacement(word == null ? found.group() : word);
      });
    }
    if (node instanceof List) {
      List<Object> out = new ArrayList<>();
      list(node).forEach((one) -> out.add(filledIn(one, now, wordOf)));
      return out;
    }
    if (!(node instanceof Map)) {
      return node;
    }
    Map<String, Object> held = (Map<String, Object>) node;
    if (held.get("in") instanceof Number) {
      return timeAs(String.valueOf(held.getOrDefault("as", "iso")),
          now + Math.round(1000 * ((Number) held.get("in")).doubleValue()));
    }
    Map<String, Object> out = new LinkedHashMap<>();
    held.forEach((name, one) -> out.put((String) filledIn(name, now, wordOf),
        filledIn(one, now, wordOf)));
    return out;
  }

  // Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
  // `from` where and how many, else to the file's end.
  static byte[] bytesOf(Map<String, Object> kase, Object body) {
    if (body == null || body instanceof String) {
      return (body == null ? "" : (String) body).getBytes(StandardCharsets.UTF_8);
    }
    Map<String, Object> said = (Map<String, Object>) body;
    if (said.containsKey("json")) {
      return (" ".repeat((int) count(said.get("pad"))) + text(said.get("json")))
          .getBytes(StandardCharsets.UTF_8);
    }
    int from = (int) count(said.get("from"));
    int size = (int) (said.get("size") == null
        ? count(member(kase.get("file"), "size")) - from : count(said.get("size")));
    byte[] out = new byte[Math.max(0, size)];
    for (int i = 0; i < out.length; i++) {
      out[i] = BLOCK[(from + i) % BLOCK.length];
    }
    return out;
  }

  // A map with what a case states in place of its members, deep within it, where null
  // takes one out.
  static Object changed(Object held, Object given) {
    if (!(given instanceof Map)) {
      return given;
    }
    Map<String, Object> out = merged(held);
    ((Map<String, Object>) given).forEach((name, value) -> {
      Object made = changed(out.get(name), value);
      if (made == null) {
        out.remove(name);
      }
      else {
        out.put(name, made);
      }
    });
    return out;
  }

  // What a map, a list or the record of a feature has by this name.
  static Object member(Object node, String name) {
    if (node instanceof Map) {
      return ((Map<String, Object>) node).get(name);
    }
    if (node instanceof List) {
      int at = name.matches("\\d{1,4}") ? Integer.parseInt(name) : -1;
      return 0 <= at && at < list(node).size() ? list(node).get(at) : null;
    }
    return node == null ? null : fields(node).get(name);
  }

  private static Map<String, Object> fields(Object node) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (Field field : node.getClass().getFields()) {
      if (!Modifier.isStatic(field.getModifiers())) {
        try {
          field.setAccessible(true);
          out.put(field.getName(), field.get(node));
        }
        catch (IllegalAccessException | RuntimeException err) {
          out.put(field.getName(), null);
        }
      }
    }
    return out;
  }

  // A value as data: of an object of this SDK its public fields.
  private static Object plain(Object node, Set<Object> within) {
    if (node instanceof byte[]) {
      return new String((byte[]) node, StandardCharsets.ISO_8859_1);
    }
    boolean own = node != null && node.getClass().getName().startsWith("JAVAPACKAGE.");
    if (!own && !(node instanceof Map) && !(node instanceof List)) {
      return node == null || node instanceof Number || node instanceof Boolean ? node
          : String.valueOf(node);
    }
    if (!within.add(node)) {
      return null;
    }
    Object out;
    if (node instanceof List) {
      List<Object> items = new ArrayList<>();
      list(node).forEach((one) -> items.add(plain(one, within)));
      out = items;
    }
    else {
      Map<String, Object> items = new LinkedHashMap<>();
      (own && !(node instanceof Map) ? fields(node) : merged(node))
          .forEach((name, one) -> items.put(name, plain(one, within)));
      out = items;
    }
    within.remove(node);
    return out;
  }

  static String text(Object node) {
    Object value = plain(node, Collections.newSetFromMap(new IdentityHashMap<>()));
    return Struct.jsonify(value, Map.of("indent", 0));
  }

  static String quoted(Throwable err) {
    StringWriter trace = new StringWriter();
    err.printStackTrace(new PrintWriter(trace));
    return err.getMessage() + "\n" + trace
        + (err instanceof SdkError ? text(((SdkError) err).toMap()) : "");
  }

  // Whether two values are the same as data, whatever the kind of their numbers.
  static boolean same(Object got, Object want) {
    if (got instanceof Number && want instanceof Number) {
      return 0 == new BigDecimal(got.toString()).compareTo(new BigDecimal(want.toString()));
    }
    if (got instanceof Map && want instanceof Map) {
      Set<String> names = merged(got).keySet();
      return names.equals(merged(want).keySet())
          && names.stream().allMatch((name) -> same(member(got, name), member(want, name)));
    }
    if (got instanceof List && want instanceof List) {
      return list(got).size() == list(want).size() && indexes(list(want)).stream()
          .allMatch((name) -> same(member(got, name), member(want, name)));
    }
    return Objects.equals(got, want);
  }

  // How a value differs from what a case says of it, if anything: a map names only
  // what the case is about, null is nothing, and `#ANY` is anything else.
  static List<String> differs(Object got, Object want, String at) {
    if (want == UNSAID) {
      return List.of();
    }
    if (want instanceof Map || want instanceof List) {
      List<String> out = new ArrayList<>();
      for (String name : want instanceof Map ? ((Map<String, Object>) want).keySet()
          : new TreeSet<>(indexes(list(want)))) {
        out.addAll(differs(member(got, name), member(want, name), at + "." + name));
      }
      return out;
    }
    return ("#ANY".equals(want) ? got != null : same(got, want)) ? List.of()
        : List.of(at + " is " + text(got) + ", not " + text(want));
  }

  private static List<String> indexes(List<Object> of) {
    List<String> out = new ArrayList<>();
    for (int i = 0; i < of.size(); i++) {
      out.add(String.valueOf(i));
    }
    return out;
  }

  // The words that a text does not have in their order, and those it is to lack.
  static List<String> misses(String text, Object has, Object lacks, String at) {
    List<String> out = new ArrayList<>();
    int from = 0;
    for (Object word : list(has)) {
      int found = text.indexOf(String.valueOf(word), from);
      if (found < 0) {
        out.add(at + " lacks " + word);
      }
      else {
        from = found + String.valueOf(word).length();
      }
    }
    for (Object word : list(lacks)) {
      if (text.contains(String.valueOf(word))) {
        out.add(at + " has " + word);
      }
    }
    return out;
  }

  // The answer of an endpoint that has this for its record, where the model takes it from.
  static Map<String, Object> recorded(Map<String, Object> point, Object record,
      Map<String, Object> headers) {
    Matcher res = RESPONSE.matcher(String.valueOf(
        BinaryTest.mapOf(point, "transform").get("res")));
    Map<String, Object> json = new LinkedHashMap<>();
    RunnerSupport.place(json, res.matches() ? res.group(1) : "body", record, true);
    return map("headers", merged(map("content-type", "application/json"), headers),
        "body", map("json", json.get("body")));
  }
}
