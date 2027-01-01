package JAVAPACKAGE.sdktest;

// The API of a shared case of an upload in numbered parts: what it holds each request against, and
// what it answers where the case does not say it.

import static JAVAPACKAGE.sdktest.BinaryTest.mapOf;
import static JAVAPACKAGE.sdktest.CorpusCase.bytesOf;
import static JAVAPACKAGE.sdktest.CorpusCase.changed;
import static JAVAPACKAGE.sdktest.CorpusCase.count;
import static JAVAPACKAGE.sdktest.CorpusCase.differs;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusCase.recorded;
import static JAVAPACKAGE.sdktest.CorpusCase.same;
import static JAVAPACKAGE.sdktest.CorpusCase.signature;
import static JAVAPACKAGE.sdktest.CorpusCase.text;

import java.net.URLDecoder;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Function;
import java.util.stream.Collectors;

import JAVAPACKAGE.sdktest.CorpusCase.Got;
import JAVAPACKAGE.utility.Json;

@SuppressWarnings({"unchecked"})
abstract class PartsApi extends PartsUploads {

  final Map<String, Object> facts;
  final Map<String, Object> part;
  final Map<String, Object> complete;
  final String field;

  PartsApi(Map<String, Object> kase, String entity) {
    super(kase, entity);
    this.facts = factsOf(entity);
    this.part = mapOf(this.facts, "part");
    this.complete = mapOf(this.facts, "complete");
    this.field = keyOf(entity).field();
  }

  final List<Object> parts() {
    return list(mapOf(this.kase, "file").get("parts"));
  }

  private void wrong(String what) {
    note("wire", List.of(what));
  }

  private void isPart(byte[] bytes, int n) {
    Map<String, Object> is = valuesOf(n);
    if (!Arrays.equals(bytes,
        bytesOf(this.kase, map("from", is.get("offset"), "size", is.get("size"))))) {
      wrong("its " + bytes.length + " byte(s) are not part " + n);
    }
  }

  // The bytes of the file that a form has under a name.
  private static byte[] fileIn(byte[] body, Object field) {
    String form = new String(body, StandardCharsets.ISO_8859_1);
    int from = form.indexOf("\r\n\r\n", form.indexOf("; name=\"" + field + "\"")) + 4;
    int to = form.indexOf("\r\n" + form.substring(0, form.indexOf("\r\n")), from);
    return Arrays.copyOfRange(body, from, to);
  }

  static Map<String, Object> searched(String query) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (String pair : query.isEmpty() ? new String[0] : query.split("&")) {
      String[] parts = pair.split("=", 2);
      out.putIfAbsent(URLDecoder.decode(parts[0], StandardCharsets.UTF_8),
          URLDecoder.decode(1 < parts.length ? parts[1] : "", StandardCharsets.UTF_8));
    }
    return out;
  }

  @Override
  boolean check(Map<String, Object> want, Got got) {
    String op = (String) want.get("op");
    int n = want.get("part") == null ? parts().size() : (int) count(want.get("part"));
    if ("leg".equals(op)) {
      note("wire", differs(map("url", got.url(), "method", got.method()),
          map("url", this.url, "method", "PUT"), "it"));
      isPart(got.body(), n);
      return true;
    }
    String role = "ask".equals(op) ? "part" : op;
    Map<String, Object> args = argsOf(role, n);
    Map<String, Object> point = pointOf(role, args);
    String[] at = got.url().split("\\?", 2);
    String path = list(point.get("parts")).stream().map(String::valueOf)
        .map((one) -> !one.startsWith("{") ? one : URLEncoder.encode(String.valueOf(
            args.get(one.substring(1, one.length() - 1))), StandardCharsets.UTF_8)
            .replace("+", "%20")).collect(Collectors.joining("/"));
    note("wire", differs(map("method", got.method(), "url", at[0]), map("method",
        point.get("method"), "url", CorpusCase.ORIGIN.get("api") + "/" + path), "it"));

    Map<String, Object> bytes = mapOf(this.part, "bytes");
    if ("part".equals(op)) {
      isPart("raw".equals(bytes.get("kind")) ? got.body()
          : fileIn(got.body(), bytes.get("field")), n);
    }
    boolean json = String.valueOf(got.headers().get("content-type"))
        .startsWith("application/json");
    Object body = json ? Json.parseOrNull(new String(got.body(), StandardCharsets.UTF_8)) : null;
    Map<String, Object> query = searched(1 < at.length ? at[1] : "");
    args.forEach((name, value) -> {
      if (list(point.get("parts")).contains("{" + name + "}")) {
        return;
      }
      Object asked = declared(point, "query", name);
      Object header = declared(point, "header", name);
      Object is = asked != null ? query.get(wireOf(asked, name)) : header != null
          ? got.headers().get(wireOf(header, name).toLowerCase(Locale.ROOT)) : member(body, name);
      if ("#ANY".equals(value) ? is == null
          : !same(is, asked == null && header == null ? value : String.valueOf(value))) {
        wrong("its " + name + " is " + text(is) + ", not " + text(value));
      }
    });
    return false;
  }

  // The endpoint that a request is for: the one that asks for the most of what it is given.
  private Map<String, Object> pointOf(String role, Map<String, Object> args) {
    Map<String, Object> op = mapOf(factsOf(this.entity), role);
    return pointsOf(this.entity, op.isEmpty() ? map("op", "open".equals(role) ? "create" : role) : op)
        .stream().filter((point) -> asks(point).stream().allMatch((name) -> args.get(name) != null))
        .max(Comparator.comparingInt((point) -> asks(point).size())).orElse(Map.of());
  }

  static List<Object> asks(Map<String, Object> point) {
    return list(mapOf(point, "select").get("exist"));
  }

  private static Object declared(Map<String, Object> point, String kind, String name) {
    return list(mapOf(point, "args").get(kind)).stream()
        .filter((arg) -> name.equals(member(arg, "name"))).findFirst().orElse(null);
  }

  static String wireOf(Object arg, String name) {
    return member(arg, "orig") == null ? name : (String) member(arg, "orig");
  }

  private Map<String, Object> tags(int n) {
    Map<String, Object> out = new LinkedHashMap<>();
    textsOf(this.complete.get("item")).stream().filter((path) -> path.startsWith("header:"))
        .forEach((path) -> out.put(path.substring(7), "\"tag-" + n + "\""));
    return out;
  }

  // What the API answers, where the case does not say it: a part with values for the
  // completion to list, which a link's bytes are answered with in part.
  @Override
  Map<String, Object> reply(Map<String, Object> req, Map<String, Object> res, Got got) {
    if (res.get("record") == null && (res.get("status") != null || res.get("body") != null)) {
      return res;
    }
    String op = (String) req.get("op");
    if ("leg".equals(op)) {
      return map("headers", tags(this.asked));
    }
    String role = "ask".equals(op) ? "part" : op;
    int index = (int) count(req.get("part"));
    Map<String, Object> point =
        pointOf(role, "open".equals(role) ? this.opening : argsOf(role, index));
    Map<String, Object> headers = mapOf(res, "headers");
    switch (role) {
      case "open":
        this.uploads++;
        this.entries = new ArrayList<>();
        this.made = null;
        this.record = recordOf(this.entity, this.kase, "up-" + this.uploads, res.get("record"));
        return recorded(point, this.record, headers);
      case "load":
        this.record = merged(this.opening, recordOf(this.entity, this.kase,
            this.record.get(this.field), res.get("record")));
        return recorded(point, this.record, headers);
      case "complete":
        this.made = (Map<String, Object>) changed(this.complete.get("entity") == null
            ? merged(this.record, map("title", "finished"))
            : map(keyOf((String) this.complete.get("entity")).field(), "made-1", "title",
                "finished"), res.getOrDefault("record", Map.of()));
        return merged(res, recorded(point, this.made, headers));
      case "held":
        return recorded(point, res.get("record") != null ? res.get("record")
            : list(res.get("parts")).stream().map(this::listed).toList(), headers);
      case "part":
        return answered(req, point, index);
      default:
        return recorded(point, this.record, headers);
    }
  }

  // The API lists its parts in records of its own, with their tags bare of quotes. It
  // gives the number of each only where the completion lists nothing.
  private Object listed(Object n) {
    int index = (int) count(n);
    if (this.complete.get("list") == null) {
      return map("no", valuesOf(index).get("number"));
    }
    Object entry = this.entries.get(index);
    return unquoted(entry instanceof Map ? entry : map("tag", entry));
  }

  static Object unquoted(Object node) {
    if (node instanceof Map) {
      Map<String, Object> out = merged(node);
      out.replaceAll((name, value) -> unquoted(value));
      return out;
    }
    return node instanceof String ? ((String) node).replace("\"", "") : node;
  }

  // States a link for a part's bytes where the model says that a record has it.
  static void linked(String entity, Map<String, Object> record, Object links, String url) {
    Object slot = mapOf(mapOf(factsOf(entity), "part"), "bytes").get("slot");
    Object link = list(links).stream().filter((one) -> "write".equals(member(one, "dir"))
        && slot.equals(member(one, "slot"))).findFirst().orElseThrow();
    RunnerSupport.place(record, (String) member(link, "url"), url, true);
    if (member(link, "expires") != null) {
      RunnerSupport.place(record, (String) member(link, "expires"),
          Instant.now().plusSeconds(3600).toString(), true);
    }
  }

  private Map<String, Object> answered(Map<String, Object> req, Map<String, Object> point,
      int index) {
    int n = ++this.asked;
    boolean own = this.complete.isEmpty() && this.part.get("entity") == null;
    Map<String, Object> record =
        merged(own ? this.record : map("id", "part-" + n), map("note", "n" + n));
    Object item = this.complete.get("item");
    textsOf(item).stream().filter((path) -> !path.matches(".*[{:].*") && !"id".equals(path))
        .forEach((path) -> RunnerSupport.place(record, path, "value-" + n, true));
    Map<String, Object> headers = tags(n);
    Map<String, Object> values = valuesOf(index);
    Function<Object, Object> at = (path) -> ((String) path).startsWith("header:")
        ? headers.get(((String) path).substring(7)) : valueOf((String) path, values, record);
    Map<String, Object> listed = merged(item);
    listed.replaceAll((name, path) -> at.apply(path));
    while (this.entries.size() <= index) {
      this.entries.add(null);
    }
    this.entries.set(index, item == null ? merged(record)
        : item instanceof String ? at.apply(item) : listed);
    this.made = own ? record : this.made;
    if ("ask".equals(req.get("op"))) {
      this.url = CorpusCase.ORIGIN.get("far") + "/parts/" + n + "?sig=" + signature(n);
      linked(this.entity, record, point.get("links"), this.url);
    }
    return recorded(point, record, headers);
  }
}
