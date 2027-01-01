package JAVAPACKAGE.utility;

import java.io.InputStream;
import java.io.PrintWriter;
import java.io.Reader;
import java.io.StringWriter;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.net.URLEncoder;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collection;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.BinarySource;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.Schema;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.struct.Struct;

// Everything that leaves the pipeline passes through clean: the error, the
// explain record, the serialised context, and whatever a feature emits. A
// registered secret VALUE (and its encoded forms) is replaced wherever it
// appears in a string; a value under a sensitive KEY name is masked whatever
// it holds. Inside the pipeline data stays raw, so a hook can still read the
// header it must add to.
//
// The configuration is the registry MakeOptions builds beside the options
// (`ctx.cleancfg`): active, keys, values, mask, hint, min. It
// is a map so the registry can grow after construction - the auth step and
// the features register what they handle later.
@SuppressWarnings({"unchecked"})
public final class Clean {

  private static final int MAXDEPTH = 32;

  // How deep JSON inside JSON strings is read: each level that is written back
  // doubles the backslashes inside it.
  private static final int MAXNEST = 8;

  private static final String CIRCULAR = "[circular]";
  private static final String DEFAULT_MASK = "[redacted]";

  // A function has no place in a plain-data copy; the snapshot omits it.
  private static final Object DROP = new Object();

  // The key of what stands in for a body of bytes; its value is the kind.
  private static final String BINARY = "binary$";

  // An escape that can hide what a JSON string says from a search of the text.
  private static final Pattern ESCAPED = Pattern.compile("\\\\[\"/u\\\\]");

  // An escape that the end of a text cuts short.
  private static final Pattern CUT =
      Pattern.compile("\\\\(u[0-9a-f]{0,3})?\\z", Pattern.CASE_INSENSITIVE);

  // Where a URL begins in a text, its scheme in any case: as it stands,
  // percent-encoded or in base64.
  private static final Pattern URL_START = Pattern.compile(
      "https?(?:://|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl)", Pattern.CASE_INSENSITIVE);

  // The search of a text for held links stays linear while no link holds more
  // URLs than this.
  private static final int MOST_URLS = 8;

  // The letters that escape a character in a JSON string, and what each says.
  private static final String ESCAPES = "\"\\/bfnrt";
  private static final String CONTROLS = "\"\\/\b\f\n\r\t";

  // The links that a call holds, in every form each travels in: the URLs
  // sorted, each with the place of the longest other that it begins with, and
  // the ones that name no host, which are told by standing alone.
  private record Links(List<String> urls, int[] inner, Set<String> alone) {}

  private static final Links NO_LINKS = new Links(List.of(), new int[0], Set.of());

  // What stands in a text from one place to another, and what to write there.
  private record Span(int from, int to, String clear) {}

  // A live body of this call that is bytes, and its type. A response read as
  // text does not say how many bytes it was, so it is not sized.
  private record BinaryBody(List<Object> live, String type, boolean sized) {

    // The same object, or for a string an equal one.
    boolean holds(Object val) {
      for (Object body : this.live) {
        if (body == val || (val instanceof String && val.equals(body))) {
          return true;
        }
      }
      return false;
    }
  }

  private Clean() {}

  static final List<String> SETTINGS = List.of("active", "keys", "values", "mask", "hint", "min");

  // Each clean setting's default: the table's where the spec holds a type, else the spec's.
  static Map<String, Object> cleanDefaults() {
    Map<String, Object> out = new LinkedHashMap<>();
    for (String key : SETTINGS) {
      JAVAPACKAGE.core.OptionEntry entry = Option.OPTION.get("clean." + key);
      out.put(key, null != entry && null != entry.dflt() ? Struct.clone(entry.dflt())
          : Option.walk(Schema.optspec(), Option.path("clean." + key)));
    }
    return out;
  }

  // A context without a registry (makeError is reached with a bare one)
  // still masks by the defaults.
  static Map<String, Object> cleanConfig(Context ctx) {
    if (ctx != null && ctx.cleancfg != null) {
      return ctx.cleancfg;
    }
    return makeCleanConfig(cleanDefaults());
  }

  // The client's registry, and what this call alone masks beside it.
  private static Map<String, Object> callConfig(Context ctx) {
    Map<String, Object> cfg = cleanConfig(ctx);
    List<String> own = own(ctx);
    Links links = callLinks(ctx, min(cfg));
    if (own.isEmpty() && links == NO_LINKS) {
      return cfg;
    }
    Map<String, Object> call = new LinkedHashMap<>(cfg);
    List<String> values = new ArrayList<>(values(cfg));
    values.addAll(own);
    call.put("values", longestFirst(values));
    call.put("links", links);
    return call;
  }

  private static List<String> own(Context ctx) {
    Object own = ctx == null || ctx.out == null ? null : ctx.out.get("clean");
    return own instanceof List ? (List<String>) own : List.of();
  }

  // The links a call holds, for a copy of it: an attempt that outlives its
  // deadline must not walk records its caller may change.
  public static Object callLinks(Context ctx) {
    return callLinks(ctx, min(cleanConfig(ctx)));
  }

  // The model says where a link may stand: its name need not tell a capability.
  // None is registered, for a list holds many, and an entity keeps its own.
  private static Links callLinks(Context ctx, int min) {
    if (ctx == null || ctx.entity == null) {
      return NO_LINKS;
    }
    if (ctx.links instanceof Links) {
      return (Links) ctx.links;
    }
    Object entity = Struct.getprop(Struct.getprop(ctx.config, "entity"), ctx.entity.getName());
    if (!(Struct.getprop(entity, "links") instanceof List<?> paths)) {
      return NO_LINKS;
    }

    Set<String> met = new HashSet<>();
    Set<String> held = new HashSet<>();
    Set<String> alone = new HashSet<>();
    Consumer<Object> add = (val) -> {
      if (val instanceof String link && min <= link.length()
          && (0 <= link.indexOf('/') || 0 <= link.indexOf('?')) && met.add(link)) {
        for (String form : forms(link)) {
          List<Integer> starts = urlStarts(form);
          (starts.contains(0) && starts.size() <= MOST_URLS ? held : alone).add(form);
        }
      }
    };

    List<String[]> fields = new ArrayList<>();
    for (Object item : paths) {
      String path = String.valueOf(item);
      if (path.startsWith("header:")) {
        add.accept(Response.headerValue(ctx.response == null ? null : ctx.response.headers,
            path.substring(7)));
      }
      else {
        fields.add(path.split("\\.", -1));
      }
    }

    // The list grows as it is walked, and takes each map and list once.
    List<Object> nodes = new ArrayList<>();
    Set<Object> walked = Collections.newSetFromMap(new IdentityHashMap<>());
    Consumer<Object> walk = (val) -> {
      if ((val instanceof Map || val instanceof Collection || val instanceof Object[])
          && walked.add(val)) {
        nodes.add(val);
      }
    };
    walk.accept(ctx.entity.heldData());
    walk.accept(ctx.reqdata);
    Result result = ctx.result;
    if (result != null) {
      walk.accept(result.body);
      List<?> records = result.resdata instanceof List ? (List<?>) result.resdata
          : Collections.singletonList(result.resdata);
      for (Object record : records) {
        walk.accept(record instanceof Entity ? ((Entity) record).heldData() : record);
      }
    }
    for (int i = 0; i < nodes.size(); i++) {
      Object node = nodes.get(i);
      if (node instanceof Map) {
        for (String[] path : fields) {
          Object at = node;
          for (String name : path) {
            at = Struct.getprop(at, name, null);
          }
          add.accept(at);
        }
        ((Map<?, ?>) node).values().forEach(walk);
      }
      else {
        (node instanceof Collection ? (Collection<?>) node : Arrays.asList((Object[]) node))
            .forEach(walk);
      }
    }

    // An answer already read has its text on the response before a result is made.
    Response response = ctx.response;
    String type = Response.headerValue(response == null ? null : response.headers, "content-type");
    Object read = response == null || Response.isBinaryResponse(ctx.point, type) ? null
        : response.body;
    Object body = result == null ? null : result.body;
    // An event stream, or an answer that did not parse, has its fields there alone.
    if ((result == null || result.text == null ? read : result.text) instanceof String text
        && (body == null || Struct.getprop(body, Media.RAW_BODY, null) != null)) {
      Set<String> names = new HashSet<>();
      fields.forEach((path) -> names.add(path[path.length - 1]));
      fieldTexts(text, names).forEach(add);
    }

    return held.isEmpty() && alone.isEmpty() ? NO_LINKS : sortLinks(held, alone);
  }

  private static Links sortLinks(Set<String> held, Set<String> alone) {
    List<String> urls = new ArrayList<>(held);
    Collections.sort(urls);
    int[] inner = new int[urls.size()];
    for (int i = 0; i < inner.length; i++) {
      int at = i - 1;
      while (-1 < at && !urls.get(i).startsWith(urls.get(at))) {
        at = inner[at];
      }
      inner[i] = at;
    }
    return new Links(urls, inner, alone);
  }

  // The longest URL held that a text goes on with from a place, or null. Each
  // one that it does begins the last of them sorted before the text as well.
  private static String linkAt(Links links, String text, int from) {
    List<String> urls = links.urls();
    int at = -1;
    for (int end = urls.size(); at + 1 < end;) {
      int mid = (at + 1 + end) >>> 1;
      String url = urls.get(mid);
      int same = same(url, text, from);
      if (same == url.length() || (from + same < text.length()
          && url.charAt(same) < text.charAt(from + same))) {
        at = mid;
      }
      else {
        end = mid;
      }
    }
    int same = at < 0 ? 0 : same(urls.get(at), text, from);
    while (-1 < at && same < urls.get(at).length()) {
      at = links.inner()[at];
    }
    return at < 0 ? null : urls.get(at);
  }

  // How much of a URL a text goes on with, compared where it stands: the rest
  // of the text would be a copy.
  private static int same(String url, String text, int from) {
    int end = Math.min(url.length(), text.length() - from);
    int at = 0;
    while (at < end && url.charAt(at) == text.charAt(from + at)) {
      at++;
    }
    return at;
  }

  static Map<String, Object> makeCleanConfig(Map<String, Object> cleanopts) {
    Map<String, Object> opts = cleanopts == null ? new LinkedHashMap<>() : cleanopts;
    // Read without the monitor add() holds, by a clean or a request copying
    // the options: each read sees the list the last registration put.
    Map<String, Object> cfg = new ConcurrentHashMap<>();
    cfg.put("active", !Boolean.FALSE.equals(opts.get("active")));
    cfg.put("keys", cleanKeys(opts.get("keys")));
    cfg.put("values", new ArrayList<String>());
    cfg.put("mask", opts.get("mask") instanceof String ? opts.get("mask") : DEFAULT_MASK);
    cfg.put("hint", count(opts.get("hint"), 0));
    cfg.put("min", Math.max(1, count(opts.get("min"), 4)));
    return cfg;
  }

  private static String normkey(Object key) {
    return String.valueOf(key).toLowerCase(Locale.ROOT).replace("-", "").replace("_", "");
  }

  private static List<String> cleanKeys(Object keys) {
    List<String> out = new ArrayList<>();
    for (String k : cleanValues(keys)) {
      String nk = normkey(k);
      if (!"".equals(nk)) {
        out.add(nk);
      }
    }
    return out;
  }

  // The strings a list setting holds; anything else holds none.
  static List<String> cleanValues(Object values) {
    List<String> out = new ArrayList<>();
    if (values instanceof List) {
      for (Object v : (List<Object>) values) {
        if (v instanceof String) {
          out.add((String) v);
        }
      }
    }
    return out;
  }

  // A count is a whole number, not below zero; anything else is the default.
  private static int count(Object val, int dflt) {
    if (!(val instanceof Number n)) {
      return dflt;
    }
    double d = n.doubleValue();
    if (Double.isNaN(d) || Double.isInfinite(d) || d != Math.rint(d) || d < 0 || d > Integer.MAX_VALUE) {
      return dflt;
    }
    return (int) d;
  }

  private static boolean active(Map<String, Object> cfg) {
    return !Boolean.FALSE.equals(cfg.get("active"));
  }

  private static List<String> keys(Map<String, Object> cfg) {
    return cfg.get("keys") instanceof List ? (List<String>) cfg.get("keys") : List.of();
  }

  private static List<String> values(Map<String, Object> cfg) {
    Object values = cfg.get("values");
    return values instanceof List ? (List<String>) values : List.of();
  }

  private static String mask(Map<String, Object> cfg) {
    return cfg.get("mask") instanceof String ? (String) cfg.get("mask") : DEFAULT_MASK;
  }

  private static int hint(Map<String, Object> cfg) {
    return count(cfg.get("hint"), 0);
  }

  private static int min(Map<String, Object> cfg) {
    return Math.max(1, count(cfg.get("min"), 4));
  }

  private static Links links(Map<String, Object> cfg) {
    return cfg.get("links") instanceof Links ? (Links) cfg.get("links") : NO_LINKS;
  }

  // The encoded forms a value travels in: Basic and Bearer both carry base64,
  // a query credential is percent-encoded (both the wire form Struct.escurl
  // sends and the JavaScript form a peer SDK sends), and a JSON dump escapes
  // it.
  private static List<String> forms(String value) {
    List<String> out = new ArrayList<>();
    out.add(value);
    byte[] bytes = value.getBytes(StandardCharsets.UTF_8);
    addForm(out, Base64.getEncoder().encodeToString(bytes));
    String enc = URLEncoder.encode(value, StandardCharsets.UTF_8);
    addForm(out, enc.replace("+", "%20"));
    addForm(out, enc.replace("+", "%20").replace("%21", "!").replace("%27", "'")
        .replace("%28", "(").replace("%29", ")").replace("%7E", "~"));
    addForm(out, between(quote(value)));
    return out;
  }

  private static void addForm(List<String> out, String form) {
    if (!"".equals(form) && !out.contains(form)) {
      out.add(form);
    }
  }

  // Longest first, so a prefix of one value cannot break another.
  private static List<String> longestFirst(List<String> values) {
    values.sort((a, b) -> b.length() - a.length());
    return values;
  }

  // The values with a secret's forms among them. Idempotent; shorter than
  // `min` is not a secret the SDK can mask without blanking ordinary text.
  // Requests on other threads clean while one registers, so a registration
  // gives a new list and never changes a published one.
  private static List<String> register(List<String> held, int min, Object value) {
    if (!(value instanceof String) || ((String) value).length() < min) {
      return held;
    }
    List<String> values = new ArrayList<>(held);
    for (String form : forms((String) value)) {
      if (form.length() >= min && !values.contains(form)) {
        values.add(form);
      }
    }
    return held.size() < values.size() ? longestFirst(values) : held;
  }

  static void add(Map<String, Object> cfg, Object value) {
    synchronized (cfg) {
      cfg.put("values", List.copyOf(register(values(cfg), min(cfg), value)));
    }
  }

  static void cleanAdd(Context ctx, Object value) {
    add(cleanConfig(ctx), value);
  }

  // For a value that is a secret of this call alone, which ends with it: a
  // client that kept each would hold and search more with every download. The
  // list is made anew, since an attempt under a timeout has a copy of `out`.
  static void cleanAddCall(Context ctx, Object value) {
    Map<String, Object> cfg = cleanConfig(ctx);
    if (ctx == null || ctx.out == null) {
      add(cfg, value);
      return;
    }
    ctx.out.put("clean", register(own(ctx), min(cfg), value));
  }

  // Every scalar under a sensitive name in the options, at any depth and of
  // any shape: a credential mistyped as a map or a number is still one, and
  // a message can quote it. A key under `feature` names a feature, not a
  // field, so a feature called secrets does not make its settings secret.
  // Entity blocks (entity settings, seeded records) hold no credential, and
  // nor do rbac's rules, keyed by entity and operation names.
  static void addSensitiveOptions(Map<String, Object> cfg, Map<String, Object> opts) {
    IdentityHashMap<Object, Boolean> seen = new IdentityHashMap<>();
    for (Map.Entry<String, Object> e : opts.entrySet()) {
      String key = e.getKey();
      Object val = e.getValue();
      boolean under = sensitive(cfg, key);
      if ("entity".equals(key)) {
        continue;
      }
      if ("feature".equals(key) && val instanceof Map) {
        for (Map.Entry<?, ?> f : ((Map<?, ?>) val).entrySet()) {
          addSensitive(cfg, plain(f.getValue(), String.valueOf(f.getKey())), under, 2, seen);
        }
      }
      else if ("feature".equals(key) && val instanceof List) {
        for (Object fopts : (List<?>) val) {
          Object name = fopts instanceof Map ? ((Map<?, ?>) fopts).get("name") : null;
          addSensitive(cfg, plain(fopts, name instanceof String ? (String) name : null),
              under, 2, seen);
        }
      }
      else {
        addSensitive(cfg, "test".equals(key) ? plain(val, null) : val, under, 1, seen);
      }
    }
  }

  // A credential by its record: every scalar it holds, whatever its key.
  static void addSecret(Map<String, Object> cfg, Object val) {
    addSensitive(cfg, val, true, 0, new IdentityHashMap<>());
  }

  private static Object plain(Object block, String name) {
    if (!(block instanceof Map)) {
      return block;
    }
    Map<Object, Object> out = new LinkedHashMap<>((Map<?, ?>) block);
    out.remove("entity");
    if ("rbac".equals(name)) {
      out.remove("rules");
    }
    return out;
  }

  private static void addSensitive(Map<String, Object> cfg, Object val, boolean under,
      int depth, IdentityHashMap<Object, Boolean> seen) {
    if (val == null || MAXDEPTH <= depth) {
      return;
    }
    if (val instanceof String || val instanceof Number) {
      if (under) {
        for (String text : List.of(String.valueOf(val), Struct.stringify(val), Plain.wireText(val))) {
          add(cfg, text);
        }
      }
      return;
    }
    if (seen.containsKey(val)) {
      return;
    }
    seen.put(val, Boolean.TRUE);
    if (val instanceof Map) {
      for (Map.Entry<?, ?> e : ((Map<?, ?>) val).entrySet()) {
        addSensitive(cfg, e.getValue(), under || sensitive(cfg, e.getKey()), depth + 1, seen);
      }
    }
    else if (val instanceof Collection || val instanceof Object[]) {
      Object[] items = val instanceof Object[] ? (Object[]) val : ((Collection<?>) val).toArray();
      for (Object item : items) {
        addSensitive(cfg, item, under, depth + 1, seen);
      }
    }
  }

  private static String maskValue(Map<String, Object> cfg, String value) {
    int hint = hint(cfg);
    if (0 < hint && value.length() > 2 * hint) {
      return mask(cfg) + value.substring(value.length() - hint);
    }
    return mask(cfg);
  }

  static String cleanString(Map<String, Object> cfg, String text) {
    return cleanString(cfg, text, 0);
  }

  private static String cleanString(Map<String, Object> cfg, String text, int nest) {
    Links links = links(cfg);
    if (links.alone().contains(text)) {
      return maskValue(cfg, text);
    }
    List<Span> spans = fieldSpans(cfg, links, text, nest);
    if (!links.urls().isEmpty()) {
      spans.addAll(linkSpans(cfg, links, text));
    }
    String out = maskSpans(cfg, text, spans);
    for (String value : values(cfg)) {
      if (out.contains(value)) {
        out = out.replace(value, maskValue(cfg, value));
      }
    }
    return out;
  }

  // The secrets of a text are masked at once: a mask could hide a name or a
  // link from the next search. A registered value that holds a field, as a key
  // file does, is masked whole.
  private static String maskSpans(Map<String, Object> cfg, String text, List<Span> spans) {
    if (spans.isEmpty()) {
      return text;
    }

    for (String value : values(cfg)) {
      for (int from = text.indexOf(value); -1 < from;
          from = text.indexOf(value, from + value.length())) {
        spans.add(new Span(from, from + value.length(), maskValue(cfg, value)));
      }
    }

    spans.sort((a, b) -> a.from() == b.from() ? b.to() - a.to() : a.from() - b.from());
    StringBuilder out = new StringBuilder();
    Span last = new Span(0, 0, "");
    for (Span span : spans) {
      if (last.to() <= span.from()) {
        out.append(last.clear()).append(text, last.to(), span.from());
        last = span;
      }
      else if (last.to() < span.to()) {
        last = new Span(last.from(), span.to(), mask(cfg));
      }
    }
    return out.append(last.clear()).append(text, last.to(), text.length()).toString();
  }

  private static List<Integer> urlStarts(String text) {
    List<Integer> starts = new ArrayList<>();
    Matcher start = URL_START.matcher(text);
    for (int at = 0; at < text.length(); at++) {
      if (mayStart(text, at) && start.region(at, text.length()).lookingAt()) {
        starts.add(at);
        at = start.end() - 1;
      }
    }
    return starts;
  }

  private static List<Span> linkSpans(Map<String, Object> cfg, Links links, String text) {
    List<Span> spans = new ArrayList<>();
    for (int at : urlStarts(text)) {
      String link = linkAt(links, text, at);
      if (link != null) {
        spans.add(new Span(at, at + link.length(), maskValue(cfg, link)));
      }
    }
    return spans;
  }

  // Whether the letters at a place can begin a URL: to try the pattern at every
  // place would take half the time of a clean.
  private static boolean mayStart(String text, int at) {
    char next = at + 1 < text.length() ? text.charAt(at + 1) : ' ';
    return switch (text.charAt(at)) {
      case 'h', 'H' -> 't' == next || 'T' == next;
      case 'a', 'A', 's', 'S' -> 'h' == next || 'H' == next || 'f' == next || 'F' == next;
      default -> false;
    };
  }

  // JSON inside a text: what stands under a sensitive name, and each string
  // that holds JSON or a link in turn. A text need not begin where a string
  // does, so each quote may open one: every second quote belongs to the same
  // reading, which masks a value within another once.
  private static List<Span> fieldSpans(Map<String, Object> cfg, Links links, String text,
      int nest) {
    List<Span> spans = new ArrayList<>();
    Map<String, Boolean> named = new HashMap<>();
    int[] masked = {0, 0};
    int reading = 0;
    int next;
    for (int at = text.indexOf('"'); -1 < at;
        at = text.indexOf('"', Math.max(at + 1, next - 1))) {
      next = stringEnd(text, at);
      String token = text.substring(at, next);
      int from = fieldValue(text, next);
      if (masked[reading] <= from
          && named.computeIfAbsent(token, (name) -> sensitive(cfg, unquote(name)))) {
        int to = valueEnd(text, from);
        masked[reading] = to;
        String value = text.substring(from, to);
        if (!value.isEmpty() && !"null".equals(value)) {
          String held = unquote(value);
          spans.add(new Span(from, to, quote(held == null ? mask(cfg) : maskValue(cfg, held))));
        }
      }
      String held = ESCAPED.matcher(token).find() ? unquoteCut(token) : null;
      if (held != null) {
        String clear = nest < MAXNEST ? cleanString(cfg, held, nest + 1) : mask(cfg);
        if (!held.equals(clear)) {
          spans.add(new Span(at, next, quote(clear)));
        }
      }
      String link = links.alone().isEmpty() ? "" : between(token);
      if (links.alone().contains(link)) {
        spans.add(new Span(at + 1, at + 1 + link.length(), maskValue(cfg, link)));
      }
      reading = 1 - reading;
    }
    return spans;
  }

  // Where the value of a JSON field begins, for a name that ends at `end`; -1
  // where no value follows it.
  private static int fieldValue(String text, int end) {
    int colon = pastSpace(text, end);
    return colon < text.length() && ':' == text.charAt(colon) ? pastSpace(text, colon + 1) : -1;
  }

  // What a text states, as JSON does, for each field of these names, however it
  // spells them.
  private static List<String> fieldTexts(String text, Set<String> names) {
    List<String> out = new ArrayList<>();
    int next;
    for (int at = text.indexOf('"'); -1 < at;
        at = text.indexOf('"', Math.max(at + 1, next - 1))) {
      next = stringEnd(text, at);
      int from = fieldValue(text, next);
      if (-1 < from && from < text.length() && '"' == text.charAt(from)
          && names.contains(unquote(text.substring(at, next)))) {
        out.add(unquoteCut(text.substring(from, stringEnd(text, from))));
      }
    }
    return out;
  }

  private static int pastSpace(String text, int at) {
    int past = at;
    while (past < text.length() && text.charAt(past) <= ' ') {
      past++;
    }
    return past;
  }

  // Past the JSON string that begins at `at`.
  private static int stringEnd(String text, int at) {
    for (int i = at + 1; i < text.length(); i++) {
      char c = text.charAt(i);
      if ('\\' == c) {
        i++;
      }
      else if ('"' == c) {
        return i + 1;
      }
    }
    return text.length();
  }

  // Past the JSON value that begins at `at`, a list or a map whole.
  private static int valueEnd(String text, int at) {
    int depth = 0;
    for (int i = at; i < text.length(); i++) {
      char c = text.charAt(i);
      if ('"' == c) {
        i = stringEnd(text, i) - 1;
        if (0 == depth) {
          return i + 1;
        }
      }
      else if ('{' == c || '[' == c) {
        depth++;
      }
      else if ('}' == c || ']' == c) {
        if (0 == depth) {
          return i;
        }
        if (0 == --depth) {
          return i + 1;
        }
      }
      else if (0 == depth && (',' == c || c <= ' ')) {
        return i;
      }
    }
    return text.length();
  }

  // What a JSON string says; null where the text is no whole one. The SDK's
  // own reader takes escapes that JSON has not.
  private static String unquote(String token) {
    int end = token.length() - 1;
    if (end < 1 || '"' != token.charAt(0) || '"' != token.charAt(end)) {
      return null;
    }
    if (token.indexOf('\\') < 0) {
      return token.substring(1, end);
    }
    StringBuilder out = new StringBuilder(end);
    for (int i = 1; i < end; i++) {
      char c = token.charAt(i);
      if (c < ' ' || '"' == c) {
        return null;
      }
      if ('\\' != c) {
        out.append(c);
        continue;
      }
      c = token.charAt(++i);
      int at = i < end ? ESCAPES.indexOf(c) : -1;
      if (-1 < at) {
        out.append(CONTROLS.charAt(at));
        continue;
      }
      int code = 'u' == c ? escapedCode(token, i + 1) : -1;
      if (code < 0) {
        return null;
      }
      out.append((char) code);
      i += 4;
    }
    return out.toString();
  }

  // The code that the hex digits at `at` stand for; -1 where the string ends,
  // or another character stands, before the fourth.
  private static int escapedCode(String token, int at) {
    int code = 0;
    for (int i = at; i < at + 4; i++) {
      if (!HexFormat.isHexDigit(token.charAt(i))) {
        return -1;
      }
      code = 16 * code + HexFormat.fromHexDigit(token.charAt(i));
    }
    return code;
  }

  // As JSON.stringify writes a string, which Struct.jsonify does but for half
  // of a surrogate pair.
  private static String quote(String text) {
    StringBuilder out = new StringBuilder();
    Struct.jsonify(text).codePoints().forEach((c) -> {
      if (Character.MIN_SURROGATE <= c && c <= Character.MAX_SURROGATE) {
        out.append("\\u").append(Integer.toHexString(c));
      }
      else {
        out.appendCodePoint(c);
      }
    });
    return out.toString();
  }

  // What stands between a string's quotes, the last of which a cut text lacks.
  private static String between(String token) {
    return token.substring(1, token.length() - (1 < token.length() && token.endsWith("\"") ? 1 : 0));
  }

  // As unquote, for a string that may run past the end of its text.
  private static String unquoteCut(String token) {
    String held = unquote(token);
    if (held == null) {
      held = unquote(token + '"');
    }
    return held == null ? unquote(CUT.matcher(token).replaceFirst("") + '"') : held;
  }

  static boolean sensitive(Map<String, Object> cfg, Object key) {
    if (key == null || key instanceof Number) {
      return false;
    }
    String nk = normkey(key);
    for (String k : keys(cfg)) {
      if (nk.contains(k)) {
        return true;
      }
    }
    return false;
  }

  private static boolean isFunction(Object val) {
    return val instanceof Function || val instanceof Supplier || val instanceof Consumer
        || val instanceof BiFunction || val instanceof Runnable
        || val instanceof Utility.CtxFn || val instanceof Utility.CleanFn
        || val instanceof Utility.CleanAddFn || val instanceof Utility.MakeErrorFn
        || val instanceof Utility.FeatureFn || val instanceof Utility.HookFn
        || val instanceof Utility.FetcherFn || val instanceof Utility.MakeContextFn
        || val instanceof Utility.ParamFn
        || val.getClass().isSynthetic();
  }

  private static boolean isScalar(Object val) {
    return val instanceof Number || val instanceof Boolean || val instanceof Character
        || val instanceof Enum;
  }

  private static String stackOf(Throwable err) {
    StringWriter sw = new StringWriter();
    err.printStackTrace(new PrintWriter(sw));
    return sw.toString();
  }

  // The UTF-8 length a string is sent with, counted rather than encoded.
  private static int utf8Length(String text) {
    int n = 0;
    for (int i = 0; i < text.length(); i++) {
      char c = text.charAt(i);
      if (c < 0x80) {
        n += 1;
      }
      else if (c < 0x800) {
        n += 2;
      }
      else if (!Character.isSurrogate(c)) {
        n += 3;
      }
      else if (Character.isHighSurrogate(c) && i + 1 < text.length()
          && Character.isLowSurrogate(text.charAt(i + 1))) {
        n += 4;
        i++;
      }
      else {
        // An unpaired half is sent as one replacement byte.
        n += 1;
      }
    }
    return n;
  }

  // The request body of a point the model marks binary, and a response body
  // that is bytes. A string shorter than the registry accepts is not told
  // from ordinary text.
  private static List<BinaryBody> binaryBodies(Context ctx, Map<String, Object> cfg) {
    List<BinaryBody> bodies = new ArrayList<>();
    if (ctx == null) {
      return bodies;
    }

    Object body = Struct.getprop(ctx.point, "body");
    if ("raw".equals(Struct.getprop(body, "kind"))
        && Boolean.TRUE.equals(Struct.getprop(body, "binary"))) {
      Object media = Struct.getprop(body, "media");
      Object raw = ctx.sources == null ? null : ctx.sources.get(Media.RAW_BODY);
      if (raw == null && ctx.reqdata != null) {
        raw = ctx.reqdata.get(Media.RAW_BODY);
      }
      addBody(bodies, cfg, media instanceof String ? (String) media : null, true,
          ctx.spec == null ? null : ctx.spec.body, raw,
          raw instanceof BinarySource ? ((BinarySource) raw).data : null);
    }

    // An encoded multipart body, and a form body that carries a file.
    Object kind = Struct.getprop(body, "kind");
    if ("multipart".equals(kind) || ("form".equals(kind) && hasFile(body))) {
      String type = Response.headerValue(ctx.spec == null ? null : ctx.spec.headers,
          "content-type");
      addBody(bodies, cfg, type.isEmpty() ? null : type, true,
          ctx.spec == null ? null : ctx.spec.body);
    }

    if (ctx.response != null) {
      String type = Response.headerValue(ctx.response.headers, "content-type");
      if (untakenLink(ctx) || Response.isBinaryResponse(ctx.point, type)) {
        addBody(bodies, cfg, type.isEmpty() ? null : type, false, ctx.response.body,
            ctx.result == null ? null : ctx.result.text);
      }
    }

    return bodies;
  }

  // What a link states for itself is secret, so its answer's text is not shown
  // until it is taken.
  private static boolean untakenLink(Context ctx) {
    return ctx.transfer != null && ctx.transfer.get("answered") instanceof Consumer
        && (ctx.result == null || ctx.result.body == null);
  }

  private static boolean hasFile(Object body) {
    Object fields = Struct.getprop(body, "fields");
    if (fields instanceof List) {
      for (Object field : (List<?>) fields) {
        if (Boolean.TRUE.equals(Struct.getprop(field, "binary"))) {
          return true;
        }
      }
    }
    return false;
  }

  private static void addBody(List<BinaryBody> bodies, Map<String, Object> cfg, String type,
      boolean sized, Object... given) {
    List<Object> live = new ArrayList<>();
    for (Object body : given) {
      if (body != null && (!(body instanceof String) || min(cfg) <= ((String) body).length())) {
        live.add(body);
      }
    }
    if (!live.isEmpty()) {
      bodies.add(new BinaryBody(live, type, sized));
    }
  }

  // Bytes are described, never copied (ADR-006): the kind, and the size and
  // media type where they are known. A string is bytes only as a live body.
  // Null for a value that is not bytes.
  private static Map<String, Object> describeBinary(Object val, List<BinaryBody> bins) {
    BinaryBody bin = null;
    for (BinaryBody b : bins) {
      if (b.holds(val)) {
        bin = b;
        break;
      }
    }
    Map<String, Object> desc = new LinkedHashMap<>();

    if (val instanceof String) {
      if (bin == null) {
        return null;
      }
      desc.put(BINARY, "bytes");
      if (bin.sized()) {
        desc.put("size", utf8Length((String) val));
      }
    }
    else if (val instanceof byte[]) {
      desc.put(BINARY, "bytes");
      desc.put("size", ((byte[]) val).length);
    }
    else if (val instanceof ByteBuffer) {
      desc.put(BINARY, "bytes");
      desc.put("size", ((ByteBuffer) val).remaining());
    }
    else if (val instanceof InputStream || val instanceof Reader) {
      desc.put(BINARY, "stream");
    }
    else {
      return null;
    }

    if (bin != null && bin.type() != null) {
      desc.put("type", bin.type());
    }
    return desc;
  }

  // A plain-data copy of what is about to leave. Java has no toJSON hook, so
  // the SDK's own types are read the way a serialiser would: a context as
  // its record, an entity as its data, an error as its message and stack,
  // and any other object through its public fields. Functions are dropped,
  // cycles are cut, and no live object is shared with the copy - masking the
  // copy must never mask the pipeline's own spec.
  private static Object snapshot(Map<String, Object> cfg, List<BinaryBody> bin, Object val,
      Object key, int depth, IdentityHashMap<Object, Boolean> seen) {
    if (val == null || val == Struct.UNDEF) {
      return null;
    }

    if (val instanceof String) {
      if (sensitive(cfg, key)) {
        return maskValue(cfg, (String) val);
      }
      Object desc = describeBinary(val, bin);
      return desc != null ? desc : cleanString(cfg, (String) val);
    }

    if (isFunction(val) || val instanceof SdkClient || val instanceof Utility) {
      return DROP;
    }

    if (isScalar(val)) {
      return sensitive(cfg, key) ? mask(cfg) : val;
    }

    if (MAXDEPTH <= depth || seen.containsKey(val)) {
      return CIRCULAR;
    }

    if (sensitive(cfg, key)) {
      return mask(cfg);
    }

    if (val instanceof BinarySourceBase) {
      return ((BinarySourceBase) val).describe();
    }
    if (val instanceof BodyPlan) {
      return ((BodyPlan) val).describe();
    }

    Object desc = describeBinary(val, bin);
    if (desc != null) {
      return desc;
    }

    seen.put(val, Boolean.TRUE);
    try {
      if (val instanceof Map) {
        Map<String, Object> out = new LinkedHashMap<>();
        for (Map.Entry<?, ?> e : ((Map<?, ?>) val).entrySet()) {
          String k = String.valueOf(e.getKey());
          Object v = snapshot(cfg, bin, e.getValue(), k, depth + 1, seen);
          if (v != DROP) {
            out.put(cleanName(cfg, out, k), v);
          }
        }
        return out;
      }

      if (val instanceof Collection || val instanceof Object[]) {
        List<Object> out = new ArrayList<>();
        Object[] items = val instanceof Object[] ? (Object[]) val : ((Collection<?>) val).toArray();
        for (int i = 0; i < items.length; i++) {
          Object v = snapshot(cfg, bin, items[i], i, depth + 1, seen);
          out.add(v == DROP ? null : v);
        }
        return out;
      }

      if (val instanceof Context) {
        return snapshot(cfg, bin, ((Context) val).record(), key, depth + 1, seen);
      }

      if (val instanceof Entity) {
        Object data = ((Entity) val).data();
        Map<String, Object> out = new LinkedHashMap<>();
        Object v = snapshot(cfg, bin, data, key, depth + 1, seen);
        if (v instanceof Map) {
          out.putAll((Map<String, Object>) v);
        }
        out.put("voxgig$entity", ((Entity) val).getName());
        return out;
      }

      if (val instanceof Throwable) {
        Throwable err = (Throwable) val;
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("message", cleanString(cfg, String.valueOf(err.getMessage())));
        out.put("stack", cleanString(cfg, stackOf(err)));
        out.putAll(fields(cfg, bin, val, depth, seen));
        return out;
      }

      return fields(cfg, bin, val, depth, seen);
    }
    finally {
      seen.remove(val);
    }
  }

  private static Map<String, Object> fields(Map<String, Object> cfg, List<BinaryBody> bin,
      Object val, int depth, IdentityHashMap<Object, Boolean> seen) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (Field f : val.getClass().getFields()) {
      if (Modifier.isStatic(f.getModifiers())) {
        continue;
      }
      Object fv;
      try {
        fv = f.get(val);
      }
      catch (ReflectiveOperationException | RuntimeException e) {
        continue;
      }
      Object v = snapshot(cfg, bin, fv, f.getName(), depth + 1, seen);
      if (v != DROP) {
        out.put(cleanName(cfg, out, f.getName()), v);
      }
    }
    return out;
  }

  // A registered value used as a property name is masked like any other
  // string; names that mask alike take a counter, so none is lost.
  private static String cleanName(Map<String, Object> cfg, Map<String, Object> out, String key) {
    String name = cleanString(cfg, key);
    if (name.equals(key) || !out.containsKey(name)) {
      return name;
    }
    int i = 1;
    while (out.containsKey(name + "#" + i)) {
      i++;
    }
    return name + "#" + i;
  }

  // With no operation there is no body to name: bytes go by type alone.
  static Object cleanWith(Map<String, Object> cfg, Object val) {
    return cleanWith(cfg, null, val);
  }

  // Clean a value on its way out. A string is redacted; the SDK's own error
  // is redacted IN PLACE (it is about to be thrown, and its identity matters
  // to the caller); anything else comes back as a masked plain-data copy.
  // A foreign exception's message cannot be rewritten, so it is replaced by
  // an SDK error with the cleaned message and the original frames; the
  // original is not attached, as a printed stack trace would show it.
  private static Object cleanWith(Map<String, Object> cfg, Context ctx, Object val) {
    if (!active(cfg)) {
      return val;
    }

    if (val instanceof String) {
      return cleanString(cfg, (String) val);
    }

    List<BinaryBody> bin = binaryBodies(ctx, cfg);

    if (val instanceof SdkError) {
      SdkError err = (SdkError) val;
      err.msg = cleanString(cfg, String.valueOf(err.msg));
      if (err.code != null) {
        err.code = cleanString(cfg, err.code);
      }
      err.result = cleanField(cfg, bin, "result", err.result);
      err.spec = cleanField(cfg, bin, "spec", err.spec);
      return err;
    }

    if (val instanceof Throwable) {
      Throwable err = (Throwable) val;
      String msg = err.getMessage() == null ? String.valueOf(err) : err.getMessage();
      SdkError out = new SdkError("", cleanString(cfg, msg), null);
      out.setStackTrace(err.getStackTrace());
      return out;
    }

    Object out = snapshot(cfg, bin, val, null, 0, new IdentityHashMap<>());
    return out == DROP ? null : out;
  }

  private static Object cleanField(Map<String, Object> cfg, List<BinaryBody> bin, String key,
      Object val) {
    if (val instanceof String) {
      return sensitive(cfg, key) ? maskValue(cfg, (String) val) : cleanString(cfg, (String) val);
    }
    if (val == null || isScalar(val)) {
      return val;
    }
    Object out = snapshot(cfg, bin, val, key, 1, new IdentityHashMap<>());
    return out == DROP ? null : out;
  }

  static Object clean(Context ctx, Object val) {
    return active(cleanConfig(ctx)) ? cleanWith(callConfig(ctx), ctx, val) : val;
  }

  // Is this key name sensitive under the context's clean configuration?
  static boolean cleanKey(Context ctx, Object key) {
    return sensitive(cleanConfig(ctx), key);
  }

  // The explain record is the caller's own map (Context keeps the instance
  // it was handed), so the cleaned copy is written back into it rather than
  // replacing it, or the caller would keep reading the raw one.
  static void cleanExplain(Context ctx) {
    Map<String, Object> explain = ctx.ctrl == null ? null : ctx.ctrl.explain;
    if (explain == null) {
      return;
    }
    Map<String, Object> cleaned = Helpers.toMapAny(clean(ctx, explain));
    if (cleaned != null && cleaned != explain) {
      Map<String, Object> live = Helpers.toMapAny(explain.get("fetchdef"));
      Map<String, Object> copied = Helpers.toMapAny(cleaned.get("fetchdef"));
      if (live != null && copied != null) {
        cleaned.put("fetchdef", sentFetchdef(copied, live));
      }
      explain.clear();
      explain.putAll(cleaned);
    }
    // With clean off it is the live result, whose data the entity holds.
    if (explain.get("result") instanceof Result live) {
      explain.put("result", live.detached());
    }
  }

  // The body is serialised here, where clean cannot mask a field by its name,
  // so only its size is kept; explain.spec.body holds the payload. A record
  // cleaned before has no body left, and keeps the size it was given.
  private static Map<String, Object> sentFetchdef(
      Map<String, Object> cleaned, Map<String, Object> live) {
    Map<String, Object> fetchdef = new LinkedHashMap<>();
    for (String key : new String[] {"url", "method", "headers"}) {
      if (cleaned.containsKey(key)) {
        fetchdef.put(key, cleaned.get(key));
      }
    }
    Object body = live.get("body");
    if (body instanceof String) {
      fetchdef.put("bodySize", ((String) body).length());
    }
    else if (body instanceof byte[]) {
      fetchdef.put("bodySize", ((byte[]) body).length);
    }
    else if (live.containsKey("bodySize")) {
      fetchdef.put("bodySize", live.get("bodySize"));
    }
    return fetchdef;
  }

  // Whether a named value is a secret: by its name, or by what it holds.
  // Answered with clean off too: a redirect asks, not a diagnostic.
  static boolean cleanSecret(Context ctx, Object key, Object value) {
    Map<String, Object> cfg = callConfig(ctx);
    return sensitive(cfg, key)
        || (value instanceof String && !value.equals(cleanString(cfg, (String) value)));
  }
}
