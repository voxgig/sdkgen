package JAVAPACKAGE.sdktest;

// The uploads in numbered parts that this SDK has, and what a case's requests hold by
// its model.

import static JAVAPACKAGE.sdktest.BinaryTest.mapOf;
import static JAVAPACKAGE.sdktest.CorpusCase.changed;
import static JAVAPACKAGE.sdktest.CorpusCase.count;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;

import java.lang.reflect.Method;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.function.BiConsumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import java.util.stream.Stream;

@SuppressWarnings({"unchecked"})
abstract class PartsUploads extends CorpusSupport {

  static final Map<String, Method> ACCESSOR = BinaryTest.accessors();

  private static final List<String> ROLES = List.of("part", "complete", "abort", "held");

  private static final Pattern BRACES = Pattern.compile("\\{([\\w:]+)\\}");
  private static final Pattern LONE = Pattern.compile("\\{(\\w+)\\}");
  private static final Pattern HASHED = Pattern.compile("\\{(md5|sha\\d+)");

  record Key(String name, String field) {}

  // The upload's entity, what opens it, and how many the API has opened.
  final String entity;
  final Map<String, Object> opening;
  int uploads = 0;
  // The API's record of each by its key, and of the one that the entity stands for.
  final Map<String, Object> records = new LinkedHashMap<>();
  Map<String, Object> record;
  // What a completion is to list of each part that the API was sent.
  List<Object> entries = new ArrayList<>();
  // How many parts were asked for, and the link of the last.
  int asked = 0;
  String url = "";
  // What the upload's entity held before a send, and what it is to hold, or answer, after it.
  Object before;
  Map<String, Object> made;

  PartsUploads(Map<String, Object> kase, String entity) {
    super(kase);
    this.entity = entity;
    this.opening = openingOf(entity, kase);
    this.open = bodyHashed() && "form".equals(kindOf(entity).get("bytes"));
  }

  // Whether the API's own signature holds a hash of the body, which a form has none of.
  static boolean bodyHashed() {
    List<Object> schemes = list(BinaryTest.config().get("schemes"));
    Map<String, Object> signer = schemes.isEmpty() ? Map.of() : mapOf(schemes.get(0), "hmac");
    return Stream.of("sign", "value").anyMatch((part) ->
        CorpusCase.text(signer.get(part)).contains("bodyhash"));
  }

  static Map<String, Object> factsOf(String entity) {
    return mapOf(modelOf(entity), "session");
  }

  private static Map<String, Object> modelOf(String entity) {
    return mapOf(mapOf(BinaryTest.config(), "entity"), entity);
  }

  static List<String> textsOf(Object item) {
    return item instanceof String ? List.of((String) item)
        : merged(item).values().stream().map(String::valueOf).toList();
  }

  static Object inside(Object from, String path) {
    Object at = from;
    for (String name : path.split("\\.")) {
      at = member(at, name);
    }
    return at;
  }

  private static long partSize(Map<String, Object> kase) {
    Map<String, Object> file = mapOf(kase, "file");
    return count(file.get("part") == null ? list(file.get("parts")).get(0) : file.get("part"));
  }

  private static List<Object> argumentsOf(Map<String, Object> point) {
    return Stream.of("params", "query", "header", "cookie")
        .flatMap((kind) -> list(mapOf(point, "args").get(kind)).stream()).toList();
  }

  // The names of what a load is to be given, which the model's facts leave out.
  static List<Object> argumentsFor(String entity, String role) {
    return !"load".equals(role) ? List.of() : pointsOf(entity, map("op", role)).stream()
        .flatMap((point) -> argumentsOf(point).stream()).map((arg) -> member(arg, "name")).toList();
  }

  static Key keyOf(String entity) {
    Map<String, Object> id = mapOf(modelOf(entity), "id");
    String name = (String) id.getOrDefault("name", "id");
    return new Key(name, (String) id.getOrDefault("field", name));
  }

  private static List<Map<String, Object>> operations(String entity) {
    return ROLES.stream().map((role) -> mapOf(factsOf(entity), role))
        .filter((op) -> !op.isEmpty()).toList();
  }

  static List<Map<String, Object>> pointsOf(String own, Map<String, Object> op) {
    return BinaryTest.points((String) op.getOrDefault("entity", own), (String) op.get("op"))
        .stream().filter((point) -> BinaryTest.slotName(point).equals(op.getOrDefault("action", "")))
        .toList();
  }

  static Map<String, Object> kindOf(String entity) {
    Map<String, Object> facts = factsOf(entity);
    Map<String, Object> part = mapOf(facts, "part");
    Map<String, Object> complete = mapOf(facts, "complete");
    Object bytes = mapOf(part, "bytes").get("kind");
    String stated = Stream.of(part.get("fields"), complete.get("item"), complete.get("fields"))
        .flatMap((item) -> textsOf(item).stream()).collect(Collectors.joining(","));
    List<Object> plugins = new ArrayList<>();
    if (HASHED.matcher(stated).find()) {
      plugins.add("digest");
    }
    if ("link".equals(bytes)) {
      plugins.add("indirect");
    }
    return map("bytes", bytes, "reads", "load".equals(part.get("op")),
        "loads", Boolean.TRUE.equals(facts.get("loads")),
        "apart", part.get("entity") != null || !List.of("create", "load").contains(part.get("op")),
        "complete", !complete.isEmpty(), "made", complete.get("entity") != null,
        "list", complete.get("list") != null, "held", facts.get("held") != null,
        "abort", facts.get("abort") != null, "ranged", stated.contains("{range}"),
        "plugins", plugins);
  }

  // What the words of a case stand for, beside a signature.
  static String wordOf(String entity, String word, int n) {
    Map<String, Object> facts = factsOf(entity);
    Map<String, Object> part = mapOf(facts, "part");
    Map<String, Object> complete = mapOf(facts, "complete");
    Object is = switch (word) {
      case "API", "FAR" -> CorpusCase.ORIGIN.get(word.toLowerCase(Locale.ROOT));
      case "NO" -> first(entity) + n;
      case "MADE" -> complete.getOrDefault("entity", entity);
      case "PARTOP" -> opKey(entity, part);
      case "WRITEOP" -> opKey(entity,
          "load".equals(part.get("op")) ? merged(part, map("op", "update")) : part);
      case "ENDOP" -> opKey(entity, complete.isEmpty() ? map("op", "create") : complete);
      case "OPENOP" -> opKey(entity, map("op", "create"));
      case "LOADOP" -> opKey(entity, map("op", "load"));
      case "GIVEUP" -> mapOf(facts, "abort").get("op");
      case "GIVEACT" -> mapOf(facts, "abort").getOrDefault("action", "");
      case "KEY" -> keyOf(entity).name();
      case "FIELD" -> keyOf(entity).field();
      default -> null;
    };
    return is == null ? null : String.valueOf(is);
  }

  private static String opKey(String entity, Map<String, Object> op) {
    return op.getOrDefault("entity", entity) + "." + op.get("op")
        + (op.get("action") == null ? "" : ":" + op.get("action"));
  }

  static long first(String entity) {
    Object first = mapOf(factsOf(entity), "part").get("first");
    return first == null ? 1 : count(first);
  }

  // What opens an upload: what its endpoint needs, the size of its parts where the API
  // says that, and what of this body another operation requires as well.
  static Map<String, Object> openingOf(String entity, Map<String, Object> kase) {
    List<Map<String, Object>> ops = operations(entity);
    List<Object> declared = ops.stream().flatMap((op) -> pointsOf(entity, op).stream())
        .flatMap((point) -> argumentsOf(point).stream()).map((arg) -> member(arg, "name")).toList();
    Map<String, Object> opening =
        merged(BinaryTest.params(pointsOf(entity, map("op", "create")).get(0)));
    ops.stream().flatMap((op) -> list(op.get("args")).stream())
        .filter((name) -> !declared.contains(name))
        .forEach((name) -> opening.put((String) name, name + "-1"));
    sized(entity, kase, opening);
    return opening;
  }

  private static void sized(String entity, Map<String, Object> kase, Map<String, Object> record) {
    Object part = mapOf(factsOf(entity), "size").get("part");
    if (part instanceof String) {
      RunnerSupport.place(record, (String) part, partSize(kase), true);
    }
  }

  static Map<String, Object> recordOf(String entity, Map<String, Object> kase, Object id,
      Object given) {
    Map<String, Object> record = new LinkedHashMap<>();
    operations(entity).stream().flatMap((op) -> textsOf(op.get("fields")).stream())
        .filter((path) -> !path.contains("{")).forEach((path) -> RunnerSupport.place(record, path,
            id + "-" + path.replaceAll("\\W", "-"), true));
    sized(entity, kase, record);
    return merged(record, map(keyOf(entity).field(), id), given);
  }

  // What the braces stand for in the nth part, or in the whole file after the last.
  Map<String, Object> valuesOf(int n) {
    Map<String, Object> file = mapOf(this.kase, "file");
    List<Object> parts = list(file.get("parts"));
    boolean one = n < parts.size();
    long from = one ? parts.stream().limit(n).mapToLong(CorpusCase::count).sum() : 0;
    long size = count(one ? parts.get(n) : file.get("size"));
    Map<String, Object> out = map("number", first(this.entity) + n, "offset", from, "size", size,
        "range", "bytes " + from + "-" + (from + size - 1) + "/" + file.get("size"));
    mapOf(file, "hash").forEach((name, all) -> out.put(name, member(all, String.valueOf(n))));
    return out;
  }

  // What a text of the model stands for: a value alone in braces keeps its type, and a
  // text without braces is a path.
  static Object valueOf(String text, Map<String, Object> values, Object from) {
    if (!text.contains("{")) {
      return inside(from, text);
    }
    Matcher lone = LONE.matcher(text);
    Object value = lone.matches() ? values.get(lone.group(1))
        : BRACES.matcher(text).replaceAll((found) -> Matcher.quoteReplacement(
            String.valueOf(values.getOrDefault(found.group(1), "#ANY"))));
    return value == null || String.valueOf(value).contains("#ANY") ? "#ANY" : value;
  }

  // What a request is to give its endpoint, by the model's names.
  Map<String, Object> argsOf(String role, int n) {
    Map<String, Object> op = mapOf(factsOf(this.entity), role);
    Map<String, Object> values = valuesOf(n);
    Map<String, Object> out = new LinkedHashMap<>();
    BiConsumer<Object, Object> give = (name, value) -> {
      if (value != null) {
        out.put((String) name, value);
      }
    };
    for (Object name : "open".equals(role) ? List.copyOf(this.opening.keySet())
        : op.get("args") == null ? argumentsFor(this.entity, role) : list(op.get("args"))) {
      give.accept(name, this.opening.get(name));
    }
    mapOf(op, "fields").forEach((name, text) -> {
      Object value = valueOf((String) text, values, this.record);
      give.accept(name, value != null && list(op.get("text")).contains(name)
          ? String.valueOf(value) : value);
    });
    if (op.get("entity") == null && !"open".equals(role)) {
      give.accept(keyOf(this.entity).name(), member(this.record, keyOf(this.entity).field()));
    }
    if ("complete".equals(role) && op.get("list") != null) {
      give.accept(op.get("list"), this.entries.stream()
          .limit(list(mapOf(this.kase, "file").get("parts")).size()).toList());
    }
    return out;
  }

  // Runs with the facts of a case. An operation takes each value whose name begins with `x-`,
  // which only a case gives it, in a header, and there each of the case's own arguments too.
  static void stating(String entity, Map<String, Object> kase, Runnable run) {
    Map<String, Object> model = modelOf(entity);
    Map<String, Object> session = factsOf(entity);
    Key key = keyOf(entity);
    Object field = Objects.requireNonNullElse(kase.get("key"), key.field());
    boolean told = mapOf(session, "size").get("part") instanceof String;
    Map<String, Object> facts = merged(map("slot", map("action", "whole")),
        changed(session, kase.getOrDefault("session", Map.of())),
        map("size", kase.containsKey("size") ? kase.get("size")
            : told ? session.get("size") : map("part", partSize(kase))));
    if (mapOf(kase, "session").containsKey("slot")) {
      facts.remove("slot");
    }
    Deque<Runnable> undo = new ArrayDeque<>();
    for (String role : Stream.concat(Stream.of("open", "load"), ROLES.stream()).toList()) {
      Map<String, Object> op = mapOf(facts, role);
      Map<String, Object> fields = new LinkedHashMap<>(mapOf(op, "fields"));
      Map<String, Object> added = new LinkedHashMap<>();
      mapOf(kase, "args").forEach((arg, reqd) -> added.put(arg, member(reqd, role)));
      added.values().removeIf((reqd) -> reqd == null);
      Map<String, Object> headers = new LinkedHashMap<>(fields);
      headers.keySet().removeIf((arg) -> !arg.startsWith("x-"));
      headers.replaceAll((arg, text) -> false);
      headers.putAll(added);
      // The model names the key of the record, which a case can spell otherwise.
      if (!op.isEmpty()) {
        fields.replaceAll((arg, text) -> key.field().equals(text) ? field : text);
        facts.put(role, merged(op, map("fields", fields, "args",
            Stream.concat(list(op.get("args")).stream(), added.keySet().stream()).toList())));
      }
      for (Map<String, Object> point : pointsOf(entity,
          op.isEmpty() ? map("op", "open".equals(role) ? "create" : role) : op)) {
        stated(undo, point, "args", merged(point.get("args"), map("header", Stream.concat(
            list(mapOf(point, "args").get("header")).stream(), headers.entrySet().stream()
                .map((arg) -> map("name", arg.getKey(), "orig", arg.getKey(), "type", "`$STRING`",
                    "kind", "header", "reqd", arg.getValue()))).toList())));
      }
    }
    stated(undo, model, "session", facts);
    stated(undo, model, "id", map("name", key.name(), "field", field));
    try {
      run.run();
    }
    finally {
      undo.forEach(Runnable::run);
    }
  }

  private static void stated(Deque<Runnable> undo, Map<String, Object> node, String name,
      Object value) {
    Map<String, Object> was = new LinkedHashMap<>(node);
    undo.push(() -> {
      node.put(name, was.get(name));
      node.keySet().retainAll(was.keySet());
    });
    node.put(name, value);
  }

  static List<String> uploadsFor(Map<String, Object> kase) {
    return ACCESSOR.keySet().stream()
        .filter((entity) -> "parts".equals(factsOf(entity).get("dialect"))).sorted()
        .filter((entity) -> {
          Map<String, Object> kind = kindOf(entity);
          return list(kind.get("plugins")).stream().allMatch((one) -> BinaryTest.has((String) one))
              && mapOf(kase, "upload").entrySet().stream().allMatch((want) ->
                  want.getValue() instanceof List ? list(want.getValue()).contains(
                      kind.get(want.getKey())) : want.getValue().equals(kind.get(want.getKey())));
        }).toList();
  }
}
