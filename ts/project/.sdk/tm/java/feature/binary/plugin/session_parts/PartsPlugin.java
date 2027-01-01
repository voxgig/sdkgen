package JAVAPACKAGE.feature.binary.plugin.session_parts;

import java.io.IOException;
import java.io.InputStream;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Future;
import java.util.function.Function;
import java.util.function.Predicate;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import java.util.stream.Stream;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.BinaryMock;
import JAVAPACKAGE.core.BinarySource;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Heard;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.feature.binary.BinarySession;
import JAVAPACKAGE.utility.BodyPlan;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.OpKey;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Param;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;

/**
 * The binary feature's session-parts plugin: an entity whose upload goes in
 * parts. Each append is one part, run as an operation of its own, and the last
 * is followed by the operation that completes the file.
 */
@SuppressWarnings({"unchecked"})
public final class PartsPlugin implements BinaryFeature.Parts {

  public static final PartsPlugin PLUGIN = new PartsPlugin();

  private static final long MAX_BUFFER = 16777216;

  // What one array can hold, whatever the option says.
  private static final long ARRAY_MAX = Integer.MAX_VALUE - 8;

  // The answers after which the same request can succeed, beside a 5xx and none.
  private static final List<Integer> PASSING = List.of(408, 425, 429);

  // The refusals of a completion that no list of parts explains.
  private static final List<Integer> UNEXPLAINED = List.of(401, 403, 404, 410);

  private static final List<String> WRITES = List.of("create", "update", "patch");

  private static final List<String> HASHES = List.of("md5", "sha1", "sha256", "sha512");

  // The values that the model names in braces. One alone is sent as the number it is.
  private static final Pattern BRACES = Pattern.compile("\\{(\\w+)(:hex)?\\}");
  private static final Pattern LONE = Pattern.compile("\\{(number|offset|size)\\}");

  private static final List<String> ARGUMENTS = List.of("params", "query", "header", "cookie");

  private static final Pattern DIGITS = Pattern.compile("[0-9]+");

  private PartsPlugin() {}

  @Override
  public String name() {
    return BinarySession.PARTS_PLUGIN;
  }

  // One operation of a session, as the generated config resolves it.
  private record Op(String role, String entity, String op, String action, List<String> args,
      Map<String, Object> fields, List<String> text) {}

  // What the braces stand for: of one part, or of the whole file.
  private record Values(Map<String, Object> plain, Map<String, BinaryFeature.Checksum> sums) {
    Object filled(String text) {
      Matcher lone = LONE.matcher(text);
      return lone.matches() ? this.plain.get(lone.group(1))
          : BRACES.matcher(text).replaceAll((found) -> Matcher.quoteReplacement(
              HASHES.contains(found.group(1))
                  ? this.sums.get(found.group(1)).digest(found.group(2) != null)
                  : String.valueOf(this.plain.get(found.group(1)))));
    }
  }

  private static boolean scalar(Object value) {
    return value instanceof String || value instanceof Number || value instanceof Boolean;
  }

  private static Map<String, Object> map(Object value) {
    return value instanceof Map ? (Map<String, Object>) value : Map.of();
  }

  private static List<Object> list(Object value) {
    return value instanceof List ? (List<Object>) value : List.of();
  }

  private static Map<String, Object> merged(Map<String, Object> first, Map<String, Object> then) {
    Map<String, Object> out = new LinkedHashMap<>(first);
    out.putAll(then);
    return out;
  }

  private static Long counted(Object value) {
    Object number = value;
    if (value instanceof String && DIGITS.matcher((String) value).matches()) {
      number = ((String) value).length() < 19 ? (Object) Long.valueOf((String) value) : null;
    }
    return BinarySession.whole(number) ? (Long) ((Number) number).longValue() : null;
  }

  private static boolean braced(Object text) {
    return BRACES.matcher(String.valueOf(text)).find();
  }

  private static List<String> hashesIn(Collection<String> texts) {
    List<String> names = texts.stream()
        .flatMap((text) -> BRACES.matcher(text).results().map((found) -> found.group(1))).toList();
    return HASHES.stream().filter(names::contains).toList();
  }

  private static List<String> textsOf(Object item) {
    return (item instanceof String ? Stream.of(item) : item instanceof List ? list(item).stream()
        : map(item).values().stream()).filter(String.class::isInstance).map(String.class::cast)
        .toList();
  }

  // The paths of the values that operations take from the session's record.
  private static List<String> recordPaths(List<Op> ops) {
    return ops.stream().flatMap((op) -> textsOf(op.fields()).stream())
        .filter((path) -> !braced(path)).toList();
  }

  // The size of the parts that an upload has begun with, which the rest of it keeps.
  private static Long begun(BinarySession.State state) {
    return state.resumed || (state.offset != null && 0 < state.offset) ? state.part : null;
  }

  private static int statusOf(RuntimeException err) {
    return err instanceof SdkError ? ((SdkError) err).status : -1;
  }

  // Whether another request can be answered otherwise: none answered this one, or
  // its answer says so.
  private static boolean passing(RuntimeException err) {
    int status = statusOf(err);
    return PASSING.contains(status) || 500 <= status
        || (status < 300 && !BinarySession.refusal(err));
  }

  // A value as it is compared: an entity tag without its quotes or its mark as weak.
  private static String compared(Object value) {
    return value instanceof Map || value instanceof List ? Struct.jsonify(value, Map.of("indent", 0))
        : Plain.wireText(value).replaceFirst("^W/", "").replaceFirst("^\"(.*)\"\\z", "$1");
  }

  private static List<String> valuesIn(Object record) {
    Collection<Object> values = record instanceof List ? list(record) : map(record).values();
    return values.stream().flatMap((value) -> value instanceof Map
        ? Stream.concat(Stream.of(compared(value)), valuesIn(value).stream())
        : Stream.of(compared(value))).toList();
  }

  // Whether a record of the API's own list is of the part that an entry names.
  private static boolean lists(Object record, Object entry) {
    List<String> values = valuesIn(record);
    return !(entry instanceof Map) ? values.contains(compared(entry))
        : map(entry).entrySet().stream().filter((one) -> one.getValue() != null).allMatch((one) -> {
          Object stated = Struct.getprop(record, one.getKey(), null);
          return stated == null ? values.contains(compared(one.getValue()))
              : compared(stated).equals(compared(one.getValue()));
        });
  }

  // An entity as the upload's operations see it.
  private record Upload(SdkEntity entity, Context ctx, Map<String, Object> session, String name,
      String field) {

    static Upload of(SdkEntity entity, Context ctx) {
      Object fact = Struct.getpath(ctx.config, List.of("entity", entity.getName()));
      Object id = Struct.getprop(fact, "id", null);
      Object name = Struct.getprop(id, "name", null);
      Object field = Struct.getprop(id, "field", null);
      String named = name instanceof String && !"".equals(name) ? (String) name : null;
      return new Upload(entity, ctx, map(Struct.getprop(fact, "session", null)),
          named == null ? "id" : named,
          field instanceof String && !"".equals(field) ? (String) field : named == null ? "id" : named);
    }

    // The operation that has this role in the upload, else null.
    Op op(String role) {
      Map<String, Object> fact = map(this.session.get(role));
      return fact.isEmpty() ? null : new Op(role, (String) fact.get("entity"),
          (String) fact.get("op"), (String) fact.get("action"), textsOf(fact.get("args")),
          map(fact.get("fields")), textsOf(fact.get("text")));
    }

    List<Map<String, Object>> pointsOf(Op op) {
      return list(Struct.getpath(this.ctx.config, List.of("entity",
          op.entity() == null ? this.entity.getName() : op.entity(), "op", op.op(), "points")))
          .stream().map(PartsPlugin::map).toList();
    }

    // The arguments of an operation's endpoints.
    List<Object> argsOf(Op op) {
      String action = op.action() == null ? "" : op.action();
      return pointsOf(op).stream()
          .filter((point) -> action.equals(String.valueOf(map(point.get("select")).getOrDefault(
              "$action", ""))))
          .flatMap((point) -> ARGUMENTS.stream()
              .flatMap((kind) -> Param.declaredArgs(point, kind).stream())).toList();
    }

    // The plain load of the entity, with those of its arguments that are kept.
    Op load(Predicate<Object> keeps) {
      Op load = new Op("load", null, "load", null, List.of(), Map.of(), List.of());
      List<String> args = argsOf(load).stream().filter(keeps)
          .map((arg) -> (String) Struct.getprop(arg, "name", null)).toList();
      return new Op("load", null, "load", null, args, Map.of(), List.of());
    }

    // The operations of an upload, and the plain load of its entity with what that requires.
    List<Op> operations() {
      List<Op> ops = new ArrayList<>(Stream.of("part", "complete", "abort", "held").map(this::op)
          .filter((op) -> op != null).toList());
      ops.add(load((arg) -> Boolean.TRUE.equals(Struct.getprop(arg, "reqd", null))));
      return ops;
    }

    // The key of the record that an entity stands for, which its match names first.
    Object key() {
      return Stream.of(Arrays.asList(this.entity.heldMatch(), this.name),
              Arrays.asList(this.entity.heldData(), this.field))
          .map((at) -> Plain.plain(Struct.getprop(at.get(0), at.get(1), null)))
          .filter(PartsPlugin::scalar).findFirst().orElse(null);
    }

    // The record that an entity holds, unless its match names another.
    Object record() {
      Object record = this.entity.heldData();
      Object key = Struct.getprop(record, this.field, null);
      return !scalar(key) || Plain.wireText(key).equals(Plain.wireText(key())) ? record : null;
    }

    // The value at a path of the session's record, from the entity or else from what a
    // load told. A token holds each under the whole of its path.
    Object value(String path, Object told) {
      Object key = path.equals(this.field) ? key() : null;
      if (key != null) {
        return key;
      }
      for (Object from : Arrays.asList(record(), told)) {
        Object value = Struct.getprop(from, path, null);
        value = value == null ? BinarySession.valueAt(path, from, null) : value;
        if (value != null) {
          return value;
        }
      }
      return null;
    }

    // The size of each part that the API fixes, by a number or in the session's record.
    Long fixed(Object told) {
      Object part = map(this.session.get("size")).get("part");
      Long size = counted(part instanceof String ? value((String) part, told) : part);
      return size == null || size < 1 ? null : size;
    }

    // Whether a call must give an argument, for each endpoint that takes one of that name.
    List<Boolean> named(Op op, String name) {
      return argsOf(op).stream().filter((arg) -> name.equals(Struct.getprop(arg, "name", null)))
          .map((arg) -> Boolean.TRUE.equals(Struct.getprop(arg, "reqd", null))).toList();
    }

    // What the caller gave for an argument that the session leaves open. One that the
    // operation requires can also stand in the record, or in what opened the upload.
    Object arg(BinarySession.State state, Op op, String name) {
      if (name.equals(this.name)) {
        return key();
      }
      Object given = Struct.getprop(this.entity.heldMatch(), name, null);
      given = given == null ? Struct.getprop(state.given, name, null) : given;
      List<Boolean> required = named(op, name);
      if (given != null || !(required.isEmpty() || required.contains(true))) {
        return given;
      }
      Object held = Struct.getprop(record(), name, null);
      return held == null ? Struct.getprop(state.sent, name, null) : held;
    }

    // A record without its link, which is a secret that no receipt holds.
    Object unlinked(Op op, Object record) {
      Object out = Struct.clone(record);
      List<Object> facts = pointsOf(op).stream()
          .flatMap((point) -> list(point.get("links")).stream()).toList();
      for (Object fact : facts) {
        List<Object> paths = new ArrayList<>(textsOf(Struct.getprop(fact, "headers", null)));
        for (String name : List.of("url", "expires", "method", "fields", "digest")) {
          paths.add(Struct.getprop(fact, name, null));
        }
        for (Object path : paths) {
          String text = path instanceof String ? (String) path : "";
          int cut = text.lastIndexOf('.');
          Object at = cut < 0 ? out : Struct.getpath(out, text.substring(0, cut));
          if (at instanceof Map) {
            ((Map<String, Object>) at).remove(text.substring(cut + 1));
          }
        }
      }
      return out;
    }

    // An instance that runs an operation in the entity's place.
    SdkEntity instance(Op op) {
      return op.entity() == null ? BinarySession.copyOf(this.entity)
          : ((BinaryDelegate.SessionEntity) this.entity).sessionEntity(op.entity());
    }
  }

  private static final class PartsWay implements BinarySession.Way {
    private final BinaryFeature.Sending to;
    private final BinaryFeature feature;
    private final Context ctx;
    private final BinarySession.State state;
    private final Upload upload;
    private final Op part;
    private final Op complete;
    private final Map<String, Object> bytes;
    private final long first;
    private final long most;
    private long size = 0;
    // The session's record as a load told it, for what the entity does not hold.
    private Object record;
    private boolean ready = false;
    // The hashes of the whole file, once the first append has begun them.
    private Map<String, BinaryFeature.Checksum> sums;
    private Heard heard = new Heard();
    private int failures = 0;
    private boolean emptied = false;
    private SdkEntity last;
    // The parts that the API does not hold, and those of them that are still to go again.
    private List<Long> lacked = List.of();
    private final Deque<Integer> owed = new ArrayDeque<>();

    PartsWay(BinaryFeature.Sending to) {
      this.to = to;
      this.feature = to.feature();
      this.ctx = to.ctx();
      this.state = to.state();
      this.upload = Upload.of(to.entity(), to.ctx());
      this.part = this.upload.op("part");
      this.complete = this.upload.op("complete");
      Map<String, Object> stated = map(this.upload.session().get("part"));
      this.bytes = map(stated.get("bytes"));
      Long first = counted(stated.get("first"));
      this.first = first == null ? 1 : first;
      this.most = Math.min(ARRAY_MAX, Transfer.numericOption(
          Option.option(this.ctx, Option.OPTION.get("limit.buffer")), MAX_BUFFER));
    }

    @Override
    public Context ctx() {
      return this.ctx;
    }

    @Override
    public String call() {
      return "send()";
    }

    @Override
    public boolean signals() {
      return true;
    }

    private Object stated(String name) {
      return map(this.upload.session().get("complete")).get(name);
    }

    private Object sizes(String name) {
      return map(this.upload.session().get("size")).get(name);
    }

    // How far the SDK itself has counted: no request asks the API for it.
    @Override
    public BinarySession.Read offset() {
      if (!this.ready) {
        plugins();
        List<String> paths = new ArrayList<>(recordPaths(
            Stream.of(this.part, this.complete).filter((op) -> op != null).toList()));
        if (begun(this.state) == null) {
          paths.addAll(textsOf(sizes("part")));
        }
        if (this.to.source().size() < 0 && this.state.size == null) {
          paths.addAll(textsOf(sizes("total")));
        }
        reach(paths);
        this.ready = true;
      }
      Object total = sizes("total") instanceof String
          ? this.upload.value((String) sizes("total"), this.record) : null;
      return new BinarySession.Read(held(), counted(total), null, null, true);
    }

    private long held() {
      return this.state.offset == null ? 0 : this.state.offset;
    }

    // The size of each part but the last: the token's, the one that the API fixes, or
    // one that its limits allow.
    @Override
    public Long cut(long size, long chunk) {
      Long fixed = begun(this.state);
      fixed = fixed == null ? this.upload.fixed(this.record) : fixed;
      long part = fixed == null ? chosen(size, chunk) : fixed;
      if (this.most < Math.min(part, size - held()) && !this.to.source().replayable()) {
        throw this.ctx.makeError("binary_source_refused", "A stream is sent in parts that "
            + Option.path("limit.buffer") + " (" + this.most + " bytes) can hold, and each of this "
            + "upload has " + part + ": raise it, or give a source that can be read again (bytes "
            + "or a file).");
      }
      if (0 == size && statedOfPart().stream().anyMatch((text) -> text.contains("{range}"))) {
        throw this.ctx.makeError("binary_source_refused", "This upload states the range of each "
            + "part, and an empty file has none.");
      }
      this.size = size;
      this.state.part = part;
      return part;
    }

    @Override
    public BinarySession.Said append(BinarySession.Cursor cursor, long offset, long length,
        boolean last) {
      this.heard = new Heard();
      try {
        sum(cursor, offset);
        if (0 < length || (0 == this.size && !this.emptied
            && (this.state.parts == null || this.state.parts.isEmpty()))) {
          send(cursor, Math.toIntExact(offset / this.state.part));
        }
        else if (!cursor.again(offset)) {
          cursor.hold(this.ctx, offset, 0);
        }
        if (last) {
          finish(cursor);
        }
      }
      catch (RuntimeException err) {
        return failed(err);
      }
      return new BinarySession.Said(offset + length, last, null, null);
    }

    // A failure that another request can mend goes to the loop, as does a session that
    // is gone. Any other ends the call, and the token stays as good as it was.
    private BinarySession.Said failed(RuntimeException err) {
      boolean link = err instanceof SdkError
          && String.valueOf(((SdkError) err).code).startsWith("binary_link_");
      if (!this.heard.sent
          || !(passing(err) || (!link && List.of(404, 410).contains(statusOf(err))))) {
        throw err;
      }
      this.failures++;
      return new BinarySession.Said(-1, null, err, answered("retry-after"));
    }

    private String answered(String name) {
      return this.heard.headers == null ? null : this.heard.headers.get(name);
    }

    // What the model says of one part, to its own operation and to the completion.
    private List<String> statedOfPart() {
      return Stream.of(this.part.fields(), stated("item"))
          .flatMap((stated) -> textsOf(stated).stream()).toList();
    }

    private void plugins() {
      BinaryDelegate.Call call = new BinaryDelegate.Call(this.upload.entity(), this.ctx, "",
          this.part.op(), Map.of(), "write");
      List<String> texts = new ArrayList<>(statedOfPart());
      texts.addAll(textsOf(stated("fields")));
      if (!hashesIn(texts).isEmpty()) {
        this.feature.plugin(call, "digest", "An upload in parts that states a hash");
      }
      if ("link".equals(this.bytes.get("kind"))) {
        this.feature.plugin(call, "indirect", "An upload whose parts go to a link");
      }
    }

    // Loads the session once where the entity lacks one of these values.
    private void reach(List<String> paths) {
      if (Boolean.TRUE.equals(this.upload.session().get("loads"))
          && paths.stream().anyMatch((path) -> this.upload.value(path, null) == null)) {
        Op load = this.upload.load((arg) -> true);
        this.record = ((SdkEntity) ask(load, args(load, null), control())).heldData();
      }
    }

    private long chosen(long size, long chunk) {
      Function<String, Long> limit = (name) -> counted(sizes(name));
      long min = orElse(limit.apply("min"), 1);
      long max = orElse(limit.apply("max"), Long.MAX_VALUE);
      long multiple = orElse(limit.apply("multiple"), 1);
      long count = orElse(limit.apply("count"), Long.MAX_VALUE);
      long least = multiple * ceilDiv(Math.max(Math.max(min, ceilDiv(size, count)), 1), multiple);
      long most = multiple * (max / multiple);
      if (least <= most) {
        return Math.min(most, Math.max(least, chunk - chunk % multiple));
      }
      if (size <= max) {
        return Math.max(size, 1);
      }
      String limits = Stream.of(new String[] {"min", "at least ", " bytes"},
              new String[] {"max", "at most ", " bytes"},
              new String[] {"multiple", "a multiple of ", " bytes"},
              new String[] {"count", "at most ", " of them"})
          .filter((one) -> limit.apply(one[0]) != null)
          .map((one) -> one[1] + limit.apply(one[0]) + one[2]).collect(Collectors.joining(", "));
      throw this.ctx.makeError("binary_source_refused", "No size of a part suits a file of " + size
          + " bytes here: this upload takes parts of " + limits + ".");
    }

    private static long orElse(Long value, long fallback) {
      return value == null ? fallback : value;
    }

    private static long ceilDiv(long value, long by) {
      return value / by + (0 == value % by ? 0 : 1);
    }

    private Map<String, BinaryFeature.Checksum> checksums(List<String> names) {
      Map<String, BinaryFeature.Checksum> out = new LinkedHashMap<>();
      names.forEach((name) -> out.put(name,
          ((BinaryFeature.Digests) this.feature.plugin("digest")).checksum(name)));
      return out;
    }

    // Begins the hashes of the whole file, of which another call can have sent the first parts.
    private void sum(BinarySession.Cursor cursor, long offset) {
      if (this.sums != null) {
        return;
      }
      this.sums = checksums(hashesIn(textsOf(stated("fields"))));
      cursor.taps.addAll(this.sums.values());
      if (!this.sums.isEmpty() && 0 < offset) {
        through(cursor.slice(0, offset), List.of());
      }
    }

    private void through(BinarySourceBase source, Collection<? extends BinaryFeature.Hasher> sums) {
      byte[] buf = new byte[65536];
      try (InputStream in = source.open(this.ctx)) {
        for (int n = in.read(buf); 0 <= n; n = in.read(buf)) {
          for (BinaryFeature.Hasher sum : sums) {
            sum.update(buf, 0, n);
          }
        }
      }
      catch (IOException err) {
        throw new java.io.UncheckedIOException(err.getMessage(), err);
      }
    }

    // Sends one part, from memory where it fits there. What it counts as it lands is
    // set at once, so that a token taken at any time is whole.
    private void send(BinarySession.Cursor cursor, int index) {
      BinarySourceBase source = this.to.source();
      long offset = index * this.state.part;
      long size = Math.min(this.state.part, this.size - offset);
      long end = offset + size;
      this.heard = new Heard();
      BinarySourceBase piece = size <= this.most
          ? new BinarySource(cursor.hold(this.ctx, offset, size), source.name, source.type)
          : cursor.slice(offset, size);
      Map<String, BinaryFeature.Checksum> sums = checksums(hashesIn(statedOfPart()));
      if (!sums.isEmpty()) {
        through(piece, sums.values());
      }
      Values values = new Values(Map.of("number", this.first + index, "offset", offset, "size", size,
          "range", "bytes " + offset + "-" + (end - 1) + "/" + this.size), sums);
      Map<String, Object> transfer = this.to.transfer();
      transfer.putAll(Map.of("part", this.first + index, "count", held(), "total", this.size,
          "attempt", 1 + this.failures));
      ((BodyPlan.Tick) transfer.get("tick")).accept(true);

      SdkEntity told = ask(this.part, args(this.part, values), control(), piece, index);
      Object entry = stated("list") == null ? null : entry(values);
      String sha256 = held() < end ? cursor.settled(this.ctx, end) : null;
      synchronized (this.state) {
        if (held() < end) {
          this.state.offset = end;
          this.state.sha256 = sha256;
        }
        if (entry != null) {
          List<Object> parts = new ArrayList<>(
              this.state.parts == null ? List.of() : this.state.parts);
          while (parts.size() <= index) {
            parts.add(null);
          }
          parts.set(index, entry);
          this.state.parts = parts;
        }
      }
      transfer.remove("part");
      this.last = told;
      this.emptied = 0 == this.size;
    }

    // What the completion will list of the part that has just been answered.
    private Object entry(Values values) {
      Object item = stated("item");
      Object record = this.heard.record;
      Function<String, SdkError> lacks = (what) -> BinarySession.conflict(this.ctx, "answered part "
          + values.plain().get("number") + " without " + what + ", which the completion lists");
      Function<Object, Object> at = (path) -> {
        Object value = braced(path) ? values.filled((String) path)
            : BinarySession.valueAt(path, record, this.heard.headers);
        if (value == null) {
          throw lacks.apply("its " + path);
        }
        return value;
      };
      if (item instanceof String) {
        return at.apply(item);
      }
      if (item instanceof Map) {
        Map<String, Object> out = new LinkedHashMap<>();
        map(item).forEach((name, path) -> out.put(name, at.apply(path)));
        return out;
      }
      if (record == null) {
        throw lacks.apply("a record");
      }
      return this.upload.unlinked(this.part, record);
    }

    // What an operation is given: what found the upload, then what the model names.
    private Map<String, Object> args(Op op, Values values) {
      Map<String, Object> out = new LinkedHashMap<>();
      op.args().forEach((name) -> out.put(name, this.upload.arg(this.state, op, name)));
      op.fields().forEach((name, stated) -> {
        String text = String.valueOf(stated);
        Object value = values != null && braced(text) ? values.filled(text)
            : this.upload.value(text, this.record);
        out.put(name, value != null && op.text().contains(name) ? Plain.wireText(value) : value);
      });
      out.values().removeIf((value) -> value == null);
      return out;
    }

    private Object ask(Op op, Map<String, Object> args, Map<String, Object> control) {
      SdkEntity told = told(op, 0, control);
      Object answer = BinaryDelegate.run(told, op.op(), merged(args, select(op)), control);
      return answer instanceof List ? answer : told;
    }

    private SdkEntity ask(Op op, Map<String, Object> args, Map<String, Object> control,
        BinarySourceBase piece, int index) {
      SdkEntity told = told(op, index, control);
      Map<String, Object> transfer = this.feature.transfer("", "write", null, null);
      transfer.put("total", piece.size());
      if ("link".equals(this.bytes.get("kind"))) {
        OpKey.Filed filed = new OpKey.Filed(WRITES.contains(op.op()) ? op.op() : "update", op.action());
        ((BinaryFeature.Indirect) this.feature.plugin("indirect")).write(this.feature,
            new BinaryDelegate.Call(told, null, this.ctx, (String) this.bytes.get("slot"), op.op(),
                select(op), "write", filed, true), piece, Map.of("args", args), control, transfer);
        return told;
      }
      Map<String, Object> given = merged(args, select(op));
      given.put("raw".equals(this.bytes.get("kind")) ? Media.RAW_BODY
          : (String) this.bytes.get("field"), piece);
      BinaryDelegate.run(told, op.op(), given, merged(control, Map.of("transfer", transfer)));
      return told;
    }

    private static Map<String, Object> select(Op op) {
      return op.action() == null ? Map.of() : Map.of("$action", op.action());
    }

    // The instance that runs an operation of the upload, which the caller's entity
    // learns nothing from, and whose answer is heard.
    private SdkEntity told(Op op, int index, Map<String, Object> control) {
      this.heard = (Heard) control.get("heard");
      this.heard.of = new Heard.Of(this.upload.entity().getName(), this.upload.key(), op.role(),
          index, count());
      return this.upload.instance(op);
    }

    // How many parts the file has. An empty one is a part.
    private long count() {
      return this.state.part == null ? 1 : Math.max(1, ceilDiv(this.size, this.state.part));
    }

    private Map<String, Object> control() {
      Map<String, Object> ctrl = this.to.ctrl();
      Map<String, Object> out = BinarySession.innerCtrl(this.ctx, ctrl);
      out.remove("paging");
      out.putAll(Map.of("throw", true, "heard", new Heard()));
      if (ctrl != null && ctrl.get("explain") != null) {
        out.put("explain", ctrl.get("explain"));
      }
      return out;
    }

    // The end of the upload: its completion where it has one, else its last part.
    private void finish(BinarySession.Cursor cursor) {
      SdkEntity told = this.complete == null ? this.last : null;
      while (this.complete != null && told == null) {
        while (!this.owed.isEmpty()) {
          send(cursor, this.owed.peek());
          this.owed.remove();
        }
        try {
          told = completed();
        }
        catch (RuntimeException err) {
          lack(cursor, err);
        }
      }
      SdkEntity entity = this.upload.entity();
      if ((this.complete == null ? this.part : this.complete).entity() != null) {
        this.state.answer = this.complete == null ? null : told;
      }
      else if (told != null) {
        Map<String, Object> match = new LinkedHashMap<>(map(entity.heldMatch()));
        if (this.upload.key() != null) {
          match.put(this.upload.name(), this.upload.key());
        }
        entity.hold(told.heldData(), match);
      }
      this.state.answered = true;
    }

    // An API that still puts the parts together says when to ask again.
    private SdkEntity completed() {
      long attempts = BinarySession.option(
          map(this.feature.options().get("session")).get("attempts"), BinarySession.ATTEMPTS);
      Map<String, Object> args = args(this.complete, new Values(Map.of("size", this.size), this.sums));
      if (stated("list") != null) {
        args.put((String) stated("list"), this.state.parts == null ? List.of() : this.state.parts);
      }
      for (long asked = 1;; asked++) {
        SdkEntity told = (SdkEntity) ask(this.complete, args, control());
        String after = answered("retry-after");
        long wait = 202 != this.heard.status || after == null ? -1
            : Media.retryAfterMs(after, System.currentTimeMillis());
        if (wait < 0) {
          return told;
        }
        if (attempts <= asked) {
          SdkError err = BinarySession.conflict(this.ctx, "holds every part, and the API still works "
              + "on them: send again later, with the token, to ask it once more");
          err.status = this.heard.status;
          throw err;
        }
        pause(wait);
      }
    }

    // A call that was given up on meanwhile says so in its next request.
    private void pause(long wait) {
      Object signal = this.to.ctrl() == null ? null : this.to.ctrl().get("signal");
      try {
        this.feature.pause(this.ctx, wait, signal instanceof Future ? (Future<?>) signal : null);
      }
      catch (SdkError err) {
        // The request that comes next says so.
      }
    }

    // A completion that was refused goes again after the parts that the API's own list
    // lacks. Without one, or where it lacks none, the refusal stands.
    private void lack(BinarySession.Cursor cursor, RuntimeException refusal) {
      Op held = this.upload.op("held");
      Heard heard = this.heard;
      int status = statusOf(refusal);
      if (!(400 <= status && status < 500) || passing(refusal) || UNEXPLAINED.contains(status)) {
        throw refusal;
      }
      if (!this.lacked.isEmpty()) {
        throw incomplete(refusal, "also after they were sent again");
      }
      if (held == null) {
        throw refusal;
      }
      List<Object> records;
      try {
        records = listed(held);
      }
      catch (RuntimeException err) {
        if (this.heard.sent && passing(err)) {
          throw err;
        }
        this.heard = heard;
        throw refusal;
      }
      this.heard = heard;
      List<Integer> lacked = IntStream.range(0, Math.toIntExact(count())).boxed()
          .filter((index) -> records.stream().noneMatch((record) -> lists(record,
              stated("list") == null ? (Object) (this.first + index) : this.state.parts.get(index))))
          .toList();
      if (lacked.isEmpty()) {
        throw refusal;
      }
      this.lacked = lacked.stream().map((index) -> this.first + index).toList();
      if (lacked.stream().anyMatch((index) -> !cursor.again(index * this.state.part))) {
        throw incomplete(refusal, "and the source, a stream, cannot give them again");
      }
      this.owed.addAll(lacked);
    }

    // The API's own list of the parts. Each page holds one at least, which bounds how
    // many are asked for.
    private List<Object> listed(Op held) {
      Map<String, Object> control = control();
      Map<String, Object> paging = new LinkedHashMap<>();
      control.put("paging", paging);
      Map<String, Object> args = args(held, null);
      List<Object> records = new ArrayList<>();
      for (long asked = 0; asked < count(); asked++) {
        Object page = ask(held, args, control);
        for (Object one : page instanceof List ? list(page) : List.of(page)) {
          records.add(((SdkEntity) one).data());
        }
        if (!Boolean.TRUE.equals(paging.get("hasMore"))) {
          break;
        }
      }
      return records;
    }

    private SdkError incomplete(RuntimeException refusal, String why) {
      int status = statusOf(refusal);
      SdkError err = this.ctx.makeError("binary_parts_incomplete", "The API does not hold these "
          + "parts of the upload: "
          + this.lacked.stream().map(String::valueOf).collect(Collectors.joining(", "))
          + ". It refused to complete it (HTTP " + status + "), " + why + ".");
      err.status = status;
      err.initCause(refusal);
      return err;
    }
  }

  @Override
  public BinarySession.Way way(BinaryFeature.Sending to) {
    return new PartsWay(to);
  }

  // An upload begins with a create, or goes on with the record that a load finds, and
  // its other operations take what either was given, but for the key of that call.
  @Override
  public BinarySession.State found(Context ctx, BinarySession.State state) {
    String op = ctx.op == null ? "" : ctx.op.name;
    if (!("create".equals(op) || "load".equals(op))
        || Struct.getprop(Struct.getprop(ctx.point, "select", null), "$action", null) != null) {
      return state;
    }
    SdkEntity entity = (SdkEntity) ctx.entity;
    Upload upload = Upload.of(entity, ctx);
    Object key = Plain.plain(Struct.getprop(ctx.result.resdata, upload.field(), null));
    String of = scalar(key) ? Plain.wireText(key) : null;
    Map<String, Object> given = new LinkedHashMap<>();
    List<String> keys = new ArrayList<>();
    if (ctx.spec != null && ctx.spec.params != null) {
      given.putAll(ctx.spec.params);
    }
    for (String kind : List.of("query", "header", "cookie")) {
      for (Param.CallArg arg : Param.callArgs(ctx, kind)) {
        given.put(arg.name(), arg.val());
        if (arg.wire().equalsIgnoreCase(BinarySession.keyHeader(ctx))) {
          keys.add(arg.name());
        }
      }
    }
    given.keySet().removeAll(keys);
    given.values().removeIf((value) -> !scalar(value));
    BinarySession.State next = new BinarySession.State();
    next.of = of;
    next.given = given;
    if ("create".equals(op)) {
      // A match from before this create would name another record.
      if (of != null && Struct.getprop(entity.heldMatch(), upload.name(), null) != null) {
        entity.hold(entity.heldData(),
            merged(map(entity.heldMatch()), Map.of(upload.name(), key)));
      }
      next.sent = new LinkedHashMap<>();
      upload.operations().stream().flatMap((one) -> one.args().stream())
          .filter((name) -> !keys.contains(name)).forEach((name) ->
              next.sent.put(name, Plain.plain(Struct.getprop(ctx.reqdata, name, null))));
      next.sent.values().removeIf((value) -> value == null);
      return next;
    }
    if (of != null && state.of != null && !of.equals(state.of)) {
      return next;
    }
    state.of = state.of == null ? of : state.of;
    state.given = merged(state.given == null ? Map.of() : state.given, given);
    return state;
  }

  // The count of an upload is that of one record: an entity that stands for another
  // begins afresh.
  @Override
  public BinarySession.State counted(SdkEntity entity, Context ctx, BinarySession.State state) {
    Object key = Upload.of(entity, ctx).key();
    String of = key == null ? null : Plain.wireText(key);
    if (of != null && state.of != null && !of.equals(state.of)) {
      BinarySession.State next = new BinarySession.State();
      next.of = of;
      return next;
    }
    state.of = state.of == null ? of : state.of;
    return state;
  }

  // What another client needs to go on: all that the operations take from this entity.
  @Override
  public BinaryFeature.PartsToken token(SdkEntity entity, Context ctx, BinarySession.State state) {
    Upload upload = Upload.of(entity, ctx);
    List<Op> ops = upload.operations();
    Object key = upload.key();
    Map<String, Object> match = new LinkedHashMap<>();
    ops.forEach((op) -> op.args().forEach((name) -> match.put(name, upload.arg(state, op, name))));
    recordPaths(ops).forEach((path) -> match.put(path, upload.value(path, null)));
    match.put(upload.name(), key);
    match.putAll(map(entity.match()));
    match.replaceAll((name, value) -> Plain.plain(value));
    match.values().removeIf((value) -> !scalar(value));

    Map<String, Object> token = new LinkedHashMap<>();
    token.put("match", match);
    Object total = map(upload.session().get("size")).get("total");
    Long size = state.size != null ? state.size
        : total instanceof String ? counted(upload.value((String) total, null)) : null;
    synchronized (state) {
      token.put("offset", state.offset == null ? 0L : state.offset);
      token.put("size", size);
      token.put("sha256", state.sha256);
      token.put("part", state.part == null ? upload.fixed(null) : state.part);
      token.put("parts", state.parts == null ? null : Struct.clone(state.parts));
    }
    token.values().removeIf((value) -> value == null);
    return new BinaryFeature.PartsToken(token, key);
  }

  // The entity that a token stands for. Its match takes what found the upload alone, so
  // that a value of the record fills no argument that happens to have its name.
  @Override
  public BinaryFeature.PartsResumed resume(SdkEntity entity, Context ctx, Map<String, Object> token,
      Function<String, SdkError> invalid) {
    Upload upload = Upload.of(entity, ctx);
    BinarySession.State state = new BinarySession.State();
    state.offset = ((Number) token.get("offset")).longValue();
    state.size = token.get("size") == null ? null : (Long) ((Number) token.get("size")).longValue();
    state.sha256 = (String) token.get("sha256");
    state.resumed = true;
    Object part = token.get("part");
    Object parts = token.get("parts");
    if (part != null && !(BinarySession.whole(part) && 1 <= ((Number) part).longValue())) {
      throw invalid.apply("holds a size of its parts that is no whole number above 0");
    }
    state.part = part == null ? null : (Long) ((Number) part).longValue();
    if (part == null ? 0 < state.offset
        : 0 != state.offset % state.part && !state.offset.equals(state.size)) {
      throw invalid.apply("holds an offset that no part ends at");
    }
    if (parts != null && (!(parts instanceof List)
        || list(parts).stream().anyMatch((entry) -> entry == null))) {
      throw invalid.apply("holds parts that are no list of what each was answered");
    }
    long sent = part == null ? 0 : PartsWay.ceilDiv(state.offset, state.part);
    boolean empty = Long.valueOf(0).equals(state.size) && part != null && 1 == list(parts).size();
    if (parts == null ? 0 < sent && map(upload.session().get("complete")).get("list") != null
        : sent != list(parts).size() && !empty) {
      throw invalid.apply("holds another number of parts than its offset says");
    }
    state.parts = parts == null ? null : (List<Object>) Struct.clone(parts);

    List<Op> ops = upload.operations();
    List<String> recorded = new ArrayList<>(recordPaths(ops));
    ops.forEach((op) -> op.args().stream().filter((name) -> upload.named(op, name).isEmpty())
        .forEach(recorded::add));
    Map<String, Object> match = new LinkedHashMap<>(map(token.get("match")));
    SdkEntity next = (SdkEntity) entity.make();
    next.data(new LinkedHashMap<>(match));
    match.keySet().removeIf((name) -> !upload.name().equals(name) && recorded.contains(name));
    next.match(match);
    return new BinaryFeature.PartsResumed(next, counted(next, ctx, state), Upload.of(next, ctx).key());
  }

  @Override
  public BinaryMock.PartsFar far() {
    return PartsFar.FAR;
  }
}
