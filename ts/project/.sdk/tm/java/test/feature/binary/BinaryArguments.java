package JAVAPACKAGE.sdktest;

// Each call through a slot's handle takes the query, header and cookie
// arguments of its endpoint from the entity's match. The transport is
// scripted: it keeps what each request carried of them. Run by BinaryTest,
// which prints the block's counted line.

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import java.io.InputStream;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import java.util.function.BiConsumer;
import java.util.function.Predicate;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;

import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.SdkError;

@SuppressWarnings({"unchecked"})
final class BinaryArguments {

  // Cases run and failed.
  static final int[] TALLY = {0, 0};

  // Headers that state a transfer's length, coding, range or condition.
  private static final List<String> TRANSFER_HEADERS = List.of("accept-encoding",
      "content-length", "if-match", "if-none-match", "if-range", "range", "transfer-encoding");

  // Headers that the client, a transfer, or a feature that is on, sends by itself.
  private static final List<String> SET_HEADERS = Stream.of(TRANSFER_HEADERS,
      List.of("accept", "content-digest", "content-type", "cookie", "idempotency-key",
          "repr-digest", "traceparent", "user-agent", "x-client-id", "x-request-id", "x-span-id",
          "x-trace-id"),
      BinaryTest.mapOf(BinaryTest.mapOf(BinaryTest.config(), "options"), "headers").keySet())
      .flatMap((names) -> names.stream()).map((name) -> name.toLowerCase(Locale.ROOT)).toList();

  private static final List<String> KINDS = List.of("query", "header", "cookie");

  private static final byte[] FILE = ("FILE-" + "z".repeat(995)).getBytes(StandardCharsets.UTF_8);

  private BinaryArguments() {}

  record Arg(String kind, String name, String wire, Object value, boolean needed) {

    Arg with(Object other) {
      return new Arg(this.kind, this.name, this.wire, other, this.needed);
    }

    Arg changed() {
      return with(this.value instanceof Integer ? (Integer) this.value + 100
          : this.value instanceof String ? this.value + "x" : this.value);
    }

    boolean same(Arg other) {
      return this.kind.equals(other.kind) && this.name.equals(other.name)
          && this.wire.equals(other.wire);
    }
  }

  static List<Map<String, Object>> declared(Map<String, Object> point, String kind) {
    Object list = BinaryTest.mapOf(point, "args").get(kind);
    List<Map<String, Object>> out = new ArrayList<>();
    for (Object one : list instanceof List ? (List<Object>) list : List.of()) {
      out.add((Map<String, Object>) one);
    }
    return out;
  }

  private static List<Map<String, Object>> everyArg(Map<String, Object> point) {
    return Stream.of("params", "query", "header", "cookie")
        .flatMap((kind) -> declared(point, kind).stream()).toList();
  }

  private static String nameOf(Map<String, Object> arg) {
    return String.valueOf(arg.get("name"));
  }

  private static String wireOf(Map<String, Object> arg) {
    Object orig = arg.get("orig");
    return orig == null || "".equals(orig) ? nameOf(arg) : String.valueOf(orig);
  }

  // The endpoints left out, each named by one line.
  static final Set<String> LEFT = new TreeSet<>();

  // Whether a call reaches a slot's endpoint without a transfer header, for which the
  // suite has no value: else it is left out, by name. A call reaches its operation's
  // only endpoint, and the only one without an action, whatever it lacks.
  static boolean reached(BinaryTest.Slot slot) {
    long rivals = BinaryTest.points(slot.entity(), slot.op()).stream()
        .filter((one) -> !"".equals(slot.slot()) || "".equals(BinaryTest.slotName(one))).count();
    for (Map<String, Object> arg : declared(slot.point(), "header")) {
      if (1 < rivals && exist(slot.point()).contains(nameOf(arg))
          && TRANSFER_HEADERS.contains(wireOf(arg).toLowerCase(Locale.ROOT))) {
        LEFT.add("binary: " + slot.entity() + "." + slot.op()
            + ("".equals(slot.slot()) ? "" : ":" + slot.slot())
            + " left out, its endpoint requires " + wireOf(arg));
        return false;
      }
    }
    return true;
  }

  // What a slot's entity holds: what the endpoint requires, less each transfer header, and
  // less any other header sent by itself where the endpoint is its operation's only one.
  static Map<String, Object> held(BinaryTest.Slot slot) {
    Map<String, Object> out = BinaryTest.params(slot.point());
    boolean lone = 1 == BinaryTest.points(slot.entity(), slot.op()).size();
    declared(slot.point(), "header").stream()
        .filter((arg) -> (lone ? SET_HEADERS : TRANSFER_HEADERS)
            .contains(wireOf(arg).toLowerCase(Locale.ROOT)))
        .forEach((arg) -> out.remove(nameOf(arg)));
    return out;
  }

  // A value of its own for the nth argument, where its type is a plain one.
  private static Object plainValue(Map<String, Object> arg, int n) {
    return switch (String.valueOf(arg.get("type")).replaceAll("[`$]", "")) {
      case "STRING", "ANY" -> "a" + n;
      case "INTEGER", "NUMBER" -> 10 + n;
      case "BOOLEAN" -> true;
      default -> null;
    };
  }

  private static List<Object> exist(Map<String, Object> point) {
    Object names = BinaryTest.mapOf(point, "select").get("exist");
    return names instanceof List ? (List<Object>) names : List.of();
  }

  // The arguments an endpoint takes outside its path that hold one plain value,
  // each by a name no other one has.
  static List<Arg> slotArgs(Map<String, Object> point) {
    List<Arg> out = new ArrayList<>();
    List<String> names = everyArg(point).stream().map(BinaryArguments::nameOf).toList();
    for (String kind : KINDS) {
      for (Map<String, Object> arg : declared(point, kind)) {
        String name = nameOf(arg);
        String wire = wireOf(arg);
        Object value = plainValue(arg, out.size());
        if (value != null && 1 == Collections.frequency(names, name)
            && !("header".equals(kind) && SET_HEADERS.contains(wire.toLowerCase(Locale.ROOT)))) {
          out.add(new Arg(kind, name, wire, value, exist(point).contains(name)));
        }
      }
    }
    return out;
  }

  private static List<Arg> of(List<Arg> args, Predicate<Arg> when) {
    return args.stream().filter(when).toList();
  }

  private static List<Arg> changed(List<Arg> args, List<String> kinds) {
    return args.stream().map((arg) -> kinds.contains(arg.kind()) ? arg.changed() : arg).toList();
  }

  static Map<String, Object> named(List<Arg> args) {
    Map<String, Object> out = new LinkedHashMap<>();
    args.forEach((arg) -> out.put(arg.name(), arg.value()));
    return out;
  }

  private static String cased(String kind, String name) {
    return "header".equals(kind) ? name.toLowerCase(Locale.ROOT) : name;
  }

  // What a request carries under any name of these arguments, and what it is to.
  static List<String> carried(String url, Map<String, Object> def, List<Arg> args) {
    List<String> out = new ArrayList<>();
    for (String kind : KINDS) {
      BiConsumer<String, Object> note = (name, value) -> {
        if ("header".equals(kind) && SET_HEADERS.contains(cased(kind, name))) {
          return;
        }
        if (args.stream().anyMatch((arg) -> cased(kind, name).equals(cased(kind, arg.name()))
            || cased(kind, name).equals(cased(kind, arg.wire())))) {
          out.add(kind + " " + cased(kind, name) + "=" + value);
        }
      };
      Map<String, Object> headers = BinaryTest.mapOf(def, "headers");
      if ("header".equals(kind)) {
        headers.forEach(note);
        continue;
      }
      String pairs = "query".equals(kind) ? url.substring(url.indexOf('?') + 1)
          : Response.headerValue(headers, "cookie");
      for (String pair : pairs.split("query".equals(kind) ? "&" : ";")) {
        String[] parts = pair.trim().split("=", 2);
        if (2 == parts.length) {
          note.accept(URLDecoder.decode(parts[0], StandardCharsets.UTF_8),
              URLDecoder.decode(parts[1], StandardCharsets.UTF_8));
        }
      }
    }
    return out.stream().sorted().toList();
  }

  static List<String> expected(List<Arg> args) {
    return args.stream().map((arg) -> arg.kind() + " " + cased(arg.kind(), arg.wire()) + "="
        + arg.value()).sorted().toList();
  }

  // The slot's handle on an entity that holds `match` alone, and the requests
  // it sent. A read is cut short at each of the option `cuts` in turn, or
  // answered by a `record`.
  private static final class Call {
    final BinaryTest.Slot slot;
    final List<Arg> args;
    final BinaryHardening.Scripted net;
    final ProjectNameSDK sdk;
    final BinaryTest.H h;

    Call(BinaryTest.Slot slot, List<Arg> args, Map<String, Object> match, Object... options)
        throws Exception {
      Map<String, Object> o = BinaryTest.ctrl(options);
      this.slot = slot;
      this.args = args;
      this.net = new BinaryHardening.Scripted((url, def, n) ->
          o.containsKey("record") || !"load".equals(slot.op())
              ? BinaryHardening.answer(200, BinaryTest.ctrl("content-type", "application/json"),
                  "{\"id\":\"p1\"}")
              : part(slot, def, (List<Integer>) o.get("cuts")));
      this.sdk = BinaryHardening.at("http://api.test", BinaryTest.mapOf(o, "opts"), BinaryTest.ctrl(
          "params", BinaryTest.mapOf(o, "params"), "feature", BinaryTest.mapOf(o, "feature"),
          "system", BinaryTest.ctrl("fetch", this.net.fetch)));
      this.h = new BinaryTest.H(this.sdk, slot, match);
    }

    private static Map<String, Object> part(BinaryTest.Slot slot, Map<String, Object> def,
        List<Integer> cuts) {
      Matcher range = Pattern.compile("^bytes=(\\d+)-(\\d+)$").matcher(
          Response.headerValue(def.get("headers"), "range"));
      boolean ranged = range.matches();
      int start = ranged ? Integer.parseInt(range.group(1)) : 0;
      byte[] part = Arrays.copyOfRange(FILE, start,
          ranged ? Integer.parseInt(range.group(2)) + 1 : FILE.length);
      Map<String, Object> headers = BinaryHardening.typed(slot, "etag", "\"v1\"",
          "content-length", String.valueOf(part.length));
      if (ranged) {
        headers.put("content-range",
            "bytes " + start + "-" + range.group(2) + "/" + FILE.length);
      }
      return BinaryHardening.answer(ranged ? 206 : 200, headers,
          cuts == null || cuts.isEmpty() ? part : Arrays.copyOf(part, cuts.remove(0)));
    }

    void send(Map<String, Object> ctrl) throws Exception {
      if ("load".equals(this.slot.op())) {
        this.h.bytes(null, ctrl);
      }
      else {
        this.h.put(this.sdk.binary.bytes(FILE), null, ctrl);
      }
    }

    @SafeVarargs
    final void carried(List<String>... want) {
      List<List<String>> got = new ArrayList<>();
      for (int i = 0; i < this.net.calls(); i++) {
        got.add(BinaryArguments.carried(this.net.urls.get(i), this.net.defs.get(i), this.args));
      }
      assertEquals(List.of(want), got);
    }

    void saved(Path file, Map<String, Object> opts) throws Exception {
      this.h.save(file, opts, null);
      assertArrayEquals(FILE, Files.readAllBytes(file));
      Files.delete(file);
    }
  }

  private static List<Integer> cuts(int at) {
    return new ArrayList<>(List.of(at));
  }

  private static List<BinaryTest.Case> cases(BinaryTest.Slot slot) {
    List<BinaryTest.Case> out = new ArrayList<>();
    Map<String, Object> point = slot.point();
    List<Arg> args = slotArgs(point);
    List<Map<String, Object>> points = BinaryTest.points(slot.entity(), slot.op());
    if (args.isEmpty()
        || 1 != points.stream().filter((p) -> slot.slot().equals(BinaryTest.slotName(p))).count()) {
      return out;
    }

    BiConsumer<String, BinaryTest.Run> add = (name, run) -> out.add(new BinaryTest.Case(
        slot.entity() + "." + slot.op() + ":" + ("".equals(slot.slot()) ? "(unnamed)" : slot.slot())
        + ": " + name, run));
    boolean reads = "load".equals(slot.op());
    List<Arg> needed = of(args, Arg::needed);
    // The client's params are strings and numbers.
    List<Arg> query = of(args, (arg) -> "query".equals(arg.kind()) && !Boolean.TRUE.equals(arg.value()));
    java.util.function.Function<List<Arg>, Map<String, Object>> matching = (given) -> {
      Map<String, Object> match = held(slot);
      match.putAll(named(given));
      return match;
    };

    add.accept("each argument the match holds is sent once, by its own name", () -> {
      Call call = new Call(slot, args, matching.apply(args));
      call.send(null);
      List<List<String>> want = new ArrayList<>(List.of(expected(args)));
      if (reads) {
        call.h.bytes(BinaryTest.ctrl("range", BinaryTest.ctrl("start", 0, "length", 5)), null);
        want.add(expected(args));
        if (BinaryTest.has("stream")) {
          try (InputStream reader = call.h.stream(null, null)) {
            reader.readAllBytes();
          }
          want.add(expected(args));
        }
      }
      call.carried(want.toArray(new List[0]));
    });

    add.accept("an argument the match leaves out is not sent", () -> {
      Call call = new Call(slot, args, matching.apply(needed));
      call.send(null);
      call.carried(expected(needed));
    });

    List<String> names = everyArg(point).stream().map(BinaryArguments::nameOf).toList();
    List<Arg> renamed = of(args, (arg) -> !names.contains(arg.wire()));
    if (!renamed.isEmpty()) {
      add.accept("the match may hold an argument by the name it is sent under", () -> {
        Map<String, Object> match = matching.apply(args);
        renamed.forEach((arg) -> {
          match.remove(arg.name());
          match.put(arg.wire(), arg.value());
        });
        Call call = new Call(slot, args, match);
        call.send(null);
        call.carried(expected(args));
      });
    }

    add.accept("a call leaves the match as it was, and the next one sends what it then holds",
        () -> {
          List<Arg> others = changed(args, KINDS);
          Call call = new Call(slot, args, matching.apply(args));
          call.send(null);
          call.send(null);
          assertEquals(matching.apply(args), call.h.ent.match());
          call.h.ent.match(matching.apply(others));
          call.send(null);
          call.carried(expected(args), expected(args), expected(others));
        });

    args.stream().filter((arg) -> "header".equals(arg.kind())).findFirst().ifPresent((header) ->
        add.accept("a header the call passes itself is sent instead", () -> {
          Call call = new Call(slot, args, matching.apply(args));
          call.send(BinaryTest.ctrl("headers", BinaryTest.ctrl(header.wire(), "own")));
          call.carried(expected(args.stream()
              .map((arg) -> arg.same(header) ? arg.with("own") : arg).toList()));
        }));

    if (!query.isEmpty()) {
      add.accept("the match comes before the client's params, which give what it lacks", () -> {
        Call call = new Call(slot, args, matching.apply(args),
            "params", named(changed(query, KINDS)));
        call.send(null);
        Map<String, Object> less = matching.apply(args);
        query.forEach((arg) -> less.remove(arg.name()));
        call.h.ent.match(less);
        call.send(null);
        call.carried(expected(args), expected(changed(args, List.of("query"))));
      });
    }

    // An operation's only endpoint is taken whatever the match lacks.
    if (!needed.isEmpty() && !"".equals(slot.slot()) && 1 < points.size()) {
      add.accept("a required argument the match lacks stops the call before a request", () -> {
        Map<String, Object> match = matching.apply(args);
        match.remove(needed.get(needed.size() - 1).name());
        Call call = new Call(slot, args, match);
        assertEquals("point_no_match", BinaryTest.refused(() -> call.send(null)).code);
        call.carried();
      });
    }

    Map<String, Object> load = BinaryTest.points(slot.entity(), "load").stream()
        .filter((p) -> "".equals(BinaryTest.slotName(p))
            && !Boolean.TRUE.equals(BinaryTest.mapOf(p, "response").get("binary")))
        .findFirst().orElse(Map.of());
    List<Arg> shared = of(args, (arg) -> !exist(load).contains(arg.name())
        && declared(load, arg.kind()).stream().anyMatch((one) -> arg.name().equals(one.get("name"))));
    if (!shared.isEmpty()) {
      add.accept("the entity's own load takes them from its call alone", () -> {
        Call call = new Call(slot, shared, matching.apply(args), "record", true);
        Map<String, Object> match = BinaryTest.params(load);
        call.h.ent.load(new LinkedHashMap<>(match), null);
        match.putAll(named(shared));
        call.h.ent.load(match, null);
        call.carried(List.of(), expected(shared));
      });
    }

    // What every call gives, each a value of its type where that is a plain one.
    Map<String, Object> given = new LinkedHashMap<>();
    everyArg(point).stream().filter((arg) -> held(slot).containsKey(nameOf(arg)))
        .forEach((arg) -> given.put(nameOf(arg), plainValue(arg, 0)));
    if (BinaryTest.mapOf(BinaryTest.config(), "feature").containsKey("validate")
        && !given.containsValue(null)) {
      add.accept("validate passes what the match holds, strict or not", () -> {
        Map<String, Object> match = matching.apply(List.of());
        match.putAll(given);
        match.putAll(named(args));
        for (boolean strict : new boolean[] {false, true}) {
          Call call = new Call(slot, args, match, "feature", BinaryTest.ctrl("validate",
              BinaryTest.ctrl("active", true, "strict", strict)));
          call.send(null);
          call.carried(expected(args));
        }
      });
    }

    if (reads && BinaryTest.has("fs") && BinaryTest.has("resume")) {
      add.accept("a save that is resumed sends them on each request, from a kept token too", () -> {
        Path file = BinaryTest.tmpdir().resolve("args.bin");
        Call whole = new Call(slot, args, matching.apply(args), "cuts", cuts(400));
        whole.saved(file, null);
        whole.carried(expected(args), expected(args));

        Call first = new Call(slot, args, matching.apply(args),
            "opts", BinaryTest.ctrl("attempts", 1), "cuts", cuts(400));
        SdkError err = BinaryTest.refused(() ->
            first.h.save(file, BinaryTest.ctrl("keepPartial", true), null));
        assertNotNull(err.resume, err.getMessage());
        Call next = new Call(slot, args, matching.apply(args));
        next.saved(file, BinaryTest.ctrl("resume", err.resume));
        next.carried(expected(args));
      });
    }
    return out;
  }

  static List<BinaryTest.Case> cases() {
    Map<String, List<BinaryTest.Slot>> found = BinaryTest.slots();
    List<BinaryTest.Case> out = new ArrayList<>();
    found.get("read").forEach((slot) -> out.addAll(cases(slot)));
    found.get("write").forEach((slot) -> out.addAll(cases(slot)));
    return out;
  }
}
