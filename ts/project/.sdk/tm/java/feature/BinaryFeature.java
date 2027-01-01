package JAVAPACKAGE.feature;

import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.lang.ref.WeakReference;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.WeakHashMap;
import java.util.concurrent.Future;
import java.util.function.BiConsumer;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.BinaryMock;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Control;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Schema;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.binary.BinarySession;
import JAVAPACKAGE.utility.Binary;
import JAVAPACKAGE.utility.BodyPlan;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;

/**
 * Moves an entity's bytes through its binary handle: ranges, conditional
 * requests, verified downloads into memory or a plugin's sink, uploads from
 * any source, progress and cancellation. Each call is one run of the
 * entity's own operation. Its plugins arrive through Config.featurePlugins;
 * this class never names one, so a trimmed plugin leaves nothing behind.
 */
@SuppressWarnings({"unchecked"})
public class BinaryFeature extends BaseFeature implements BinaryDelegate {

  private static final long PROGRESS_INTERVAL = 100;

  private static final int CHUNK = 65536;

  private static final List<String> DIGESTS = List.of("sha-512", "sha-256");

  /** What a download is written into: memory, a caller's sink, a file. */
  public interface Sink {
    void write(byte[] buf, int off, int len);

    void commit();

    void abort();
  }

  /** A hash fed chunk by chunk, read once as base64. */
  public interface Hasher {
    void update(byte[] buf, int off, int len);

    String digest();
  }

  /** One that is read as often as an upload in parts states it. */
  public interface Checksum extends Hasher {
    String digest(boolean hex);

    @Override
    default String digest() {
      return digest(false);
    }
  }

  public interface Plugin {
    String name();
  }

  /** The stream plugin: stream sources, stream() readers and pipe() sinks. */
  public interface Streams extends Plugin {
    BinarySourceBase source(Context ctx, Object stream, Map<String, Object> opts);

    InputStream readable(InputStream chunks, Map<String, Object> transfer);

    Sink sink(Context ctx, Object target);
  }

  /** The fs plugin: path sources and the files save() and saveInto() write. */
  public interface Files extends Plugin {
    BinarySourceBase source(Context ctx, Object path, Map<String, Object> opts);

    Object target(Context ctx, Object path, Map<String, Object> opts);

    Object directory(Context ctx, Object dir);

    Object inside(Context ctx, Object dir, String name);

    /** The partial a resume token names, opened and checked before any request. */
    AutoCloseable resumePart(Context ctx, Object file, Map<String, Object> token);

    /** A fresh partial beside the file, or the kept one resumePart opened. */
    Sink sink(Context ctx, Object file, Map<String, Object> opts, AutoCloseable kept);
  }

  /** A sink whose partial file can be kept for a later resume. */
  public interface PartSink extends Sink {
    /** The partial's base name. */
    String part();

    long size();

    void truncate();

    /** The partial's bytes so far. */
    InputStream read();

    /** Closed, the file left in place. */
    void keep();

    /** The SHA-256 of what the partial holds, base64. */
    String sha256();
  }

  /** The resume plugin: the token check and the loop of a save() that survives a broken body. */
  public interface Resumes extends Plugin {
    Map<String, Object> check(Context ctx, Object token, Call call);

    void receive(ResumeEnv env, Context ctx, Response response, Map<String, Object> transfer,
        Expect expect, PartSink out);
  }

  /** The indirect plugin: files at links, and the upload sessions that links open. */
  public interface Indirect extends Plugin, Links {
    void read(BinaryFeature feature, Call call, Map<String, Object> opts,
        Map<String, Object> ctrl, Map<String, Object> transfer);

    void write(BinaryFeature feature, Call call, Object source, Map<String, Object> opts,
        Map<String, Object> ctrl, Map<String, Object> transfer);

    /** The link as data, in the transfer's `stated`; no byte moves. */
    void show(BinaryFeature feature, Call call, Map<String, Object> opts,
        Map<String, Object> ctrl, Map<String, Object> transfer);
  }

  @FunctionalInterface
  public interface Expecter {
    Expect expect(Context ctx, Response response, Map<String, Object> transfer);
  }

  @FunctionalInterface
  public interface TokenKeeper {
    void keep(Map<String, Object> token);
  }

  /**
   * What the resume plugin's loop needs of this feature for one call, as plain
   * values, so the plugin never names the feature's own methods.
   */
  public record ResumeEnv(Map<String, Object> options, boolean digests,
      java.util.function.Function<String, Hasher> hasher, Expecter expect,
      java.util.function.Function<String, String[]> offeredDigest,
      java.util.function.Function<Response, InputStream> bodyOf,
      Consumer<Response> cancelBody, String entity, String url, Map<String, Object> match,
      TokenKeeper keepToken, Consumer<String> dropToken) {

    /** Where a caller sets the feature's option of that name. */
    public String optionPath(String name) {
      return Option.featurePath("binary", name);
    }
  }

  /** A protocol of upload sessions, and the revision of it that a plugin speaks. */
  public interface Protocol extends Plugin {
    String dialect();

    String revision();

    /** Whether the dialect says completion itself. */
    default boolean signals() {
      return false;
    }
  }

  /**
   * An upload session dialect spoken by an entity's operations: what its offset
   * reads and appends carry, and how its answers read, over header maps with
   * lowercase names. An offset or size is -1 when absent and Transfer.UNFIT
   * past a safe integer.
   */
  public interface Dialect extends Protocol {
    Map<String, String> offsetHeaders();

    Map<String, String> appendHeaders(long offset, long length, boolean last);

    long offsetOf(Map<String, String> headers);

    long sizeOf(Map<String, String> headers);

    /** The largest append the server takes, or -1. */
    default long limitOf(Map<String, String> headers) {
      return -1;
    }

    default Boolean completeOf(Map<String, String> headers) {
      return null;
    }
  }

  /** A request of an upload session at a link's URL. */
  public record Asked(String method, Map<String, String> headers) {}

  /** The answer to one: its `record` is the JSON that a bodied() dialect speaks. */
  public record Answer(String phase, int status, Map<String, String> headers, Object record,
      Long size) {}

  /**
   * What an answer says of a session: an offset, size or limit is -1 when
   * absent and Transfer.UNFIT when it cannot be read, `complete` is null where
   * nothing is said, and `expires` is when the session ends.
   */
  public record Told(long offset, long size, long limit, Boolean complete, Object expires) {
    public static final Told NOTHING = new Told(-1, -1, -1, null, null);
  }

  /** An upload session dialect spoken at a URL that an answer hands out. */
  public interface LinkDialect extends Protocol, BinaryMock.SessionFar {
    @Override
    default boolean signals() {
      return false;
    }

    Asked offset(Long size);

    Asked append(long offset, long length, Long size, boolean last);

    Asked abandon();

    Told told(Answer answer);

    /** Each append but the last is a multiple of this, and none is over most(). */
    default long grain() {
      return 1;
    }

    default long most() {
      return Long.MAX_VALUE;
    }

    /** False where it takes no empty file. */
    default boolean empty() {
      return true;
    }

    /** Whether each of its requests states the size of the file. */
    default boolean sized() {
      return false;
    }

    default boolean bodied() {
      return false;
    }

    /** Whether a status outside 2xx says that a part of the file is held. */
    default boolean partial(int status) {
      return false;
    }
  }

  /** One send() of an upload in parts. */
  public record Sending(BinaryFeature feature, SdkEntity entity, Context ctx,
      BinarySession.State state, BinarySourceBase source, Map<String, Object> transfer,
      Map<String, Object> ctrl) {}

  /** What a token holds beside the names of its entity and dialect, and the record's key. */
  public record PartsToken(Map<String, Object> token, Object key) {}

  public record PartsResumed(SdkEntity next, BinarySession.State state, Object key) {}

  /** The plugin of uploads in parts, which counts for itself. */
  public interface Parts extends Plugin {
    BinarySession.Way way(Sending to);

    /** The state of an entity after a create or a load of its record. */
    BinarySession.State found(Context ctx, BinarySession.State state);

    /** The state of the record that an entity stands for now. */
    BinarySession.State counted(SdkEntity entity, Context ctx, BinarySession.State state);

    PartsToken token(SdkEntity entity, Context ctx, BinarySession.State state);

    PartsResumed resume(SdkEntity entity, Context ctx, Map<String, Object> token,
        Function<String, SdkError> invalid);

    BinaryMock.PartsFar far();
  }

  /** The digest plugin: SHA-256 and SHA-512 for a file, and the hashes that an API asks for. */
  public interface Digests extends Plugin {
    Hasher hasher(String algorithm);

    Checksum checksum(String name);
  }

  @FunctionalInterface
  private interface SinkMaker {
    Sink make(Context ctx, Map<String, Object> transfer);
  }

  /**
   * What a body must add up to: its declared length, else a bound named by
   * the option that sets it; the digest to verify; whether it is coded.
   */
  public record Expect(Long length, Long cap, String capName, String[] digest, boolean coded) {}

  // The progress counter of a transfer this feature made; its presence on a
  // transfer is how the feature knows the transfer is its own.
  private final class Tick implements BodyPlan.Tick {
    private final Map<String, Object> transfer;
    private final Consumer<Map<String, Object>> progress;
    private long last = 0;

    Tick(Map<String, Object> transfer, Consumer<Map<String, Object>> progress) {
      this.transfer = transfer;
      this.progress = progress;
    }

    BinaryFeature owner() {
      return BinaryFeature.this;
    }

    @Override
    public Runnable due(boolean last) {
      long now = System.currentTimeMillis();
      if (this.progress == null || !(last || PROGRESS_INTERVAL <= now - this.last)) {
        return () -> { };
      }
      this.last = now;
      Map<String, Object> p = new LinkedHashMap<>();
      p.put("slot", this.transfer.get("slot"));
      p.put("direction", this.transfer.get("direction"));
      p.put("count", this.transfer.get("count"));
      p.put("total", this.transfer.get("total"));
      p.put("attempt", this.transfer.get("attempt"));
      if (this.transfer.get("part") != null) {
        p.put("part", this.transfer.get("part"));
      }
      Object restarted = this.transfer.get("restarted");
      p.put("restarted", restarted instanceof Boolean ? restarted
          : 1 < ((Number) this.transfer.get("attempt")).intValue());
      return () -> {
        // A report to the caller never changes the transfer it reports on.
        try {
          this.progress.accept(p);
        }
        catch (RuntimeException err) {
          // Ignored.
        }
      };
    }
  }

  private Map<String, Object> options = new LinkedHashMap<>();
  private final Map<String, Plugin> plugins = new LinkedHashMap<>();
  private final Map<Object, Map<String, Map<String, Object>>> infos =
      Collections.synchronizedMap(new WeakHashMap<>());
  // Also the lock of what is open.
  private final Map<Object, Map<String, SlotToken>> tokens = new WeakHashMap<>();
  private final Map<String, WeakReference<Kept>> open = new LinkedHashMap<>();
  private final BinarySession sessions = new BinarySession(this);

  // A token, in a holder that each slot which keeps the same upload session
  // shares: what ends the session empties it.
  private static final class Kept {
    private Map<String, Object> token;
  }

  // The token of a slot: `own` is what of it is this slot's, whoever filled the holder.
  private record SlotToken(Kept kept, Map<String, Object> own) {}

  public BinaryFeature() {
    this.version = "0.1.0";
    this.name = "binary";
    this.active = true;
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.options = options == null ? new LinkedHashMap<>() : options;
    this.active = Boolean.TRUE.equals(this.options.get("active"));
    this.plugins.clear();
    for (Object plugin : Config.featurePlugins(this.name)) {
      if (plugin instanceof Plugin) {
        this.plugins.put(((Plugin) plugin).name(), (Plugin) plugin);
      }
    }
    if (this.active && ctx.client != null) {
      ctx.client.binaryFeature(this);
    }
  }

  /** The plugins this SDK was generated with, by name. */
  public List<String> plugins() {
    return new ArrayList<>(this.plugins.keySet());
  }

  @Override
  public SourceMaker source(String kind) {
    if ("stream".equals(kind) && this.plugins.get("stream") instanceof Streams) {
      Streams streams = (Streams) this.plugins.get("stream");
      return streams::source;
    }
    if ("path".equals(kind) && this.plugins.get("fs") instanceof Files) {
      Files files = (Files) this.plugins.get("fs");
      return files::source;
    }
    return null;
  }

  @Override
  public Links links() {
    return indirect();
  }

  private Indirect indirect() {
    Plugin plugin = this.plugins.get("indirect");
    return plugin instanceof Indirect ? (Indirect) plugin : null;
  }

  @Override
  public BinaryMock.SessionFar spoken(Object dialect) {
    Plugin plugin = this.plugins.get(BinarySession.plugin(dialect));
    return plugin instanceof LinkDialect ? (LinkDialect) plugin : null;
  }

  @Override
  public BinaryMock.PartsFar parts() {
    Plugin plugin = this.plugins.get(BinarySession.PARTS_PLUGIN);
    return plugin instanceof Parts ? ((Parts) plugin).far() : null;
  }

  /** The driver of this client's upload sessions. */
  public BinarySession sessions() {
    return this.sessions;
  }

  @Override
  public Session session(JAVAPACKAGE.core.SdkEntity entity, Context entctx,
      Map<String, Object> def) {
    return this.sessions.driver(entity, entctx, def);
  }

  /** The feature's options, for its session driver. */
  private static String optionPath(String name) {
    return Option.featurePath("binary", name);
  }

  public Map<String, Object> options() {
    return this.options;
  }

  /** An active plugin by name, or null. */
  public Plugin plugin(String name) {
    return this.plugins.get(name);
  }

  @Override
  public Map<String, Object> info(Object entity, String slot) {
    Map<String, Map<String, Object>> slots = this.infos.get(entity);
    Map<String, Object> info = slots == null ? null : slots.get(slot);
    return info == null ? null : (Map<String, Object>) copy(info);
  }

  @Override
  public Map<String, Object> token(Object entity, String slot) {
    synchronized (this.tokens) {
      SlotToken held = this.tokens.getOrDefault(entity, Map.of()).get(slot);
      if (held == null || held.kept().token == null) {
        return null;
      }
      Map<String, Object> token = new LinkedHashMap<>(held.kept().token);
      token.putAll(held.own());
      token.values().removeIf(Objects::isNull);
      return (Map<String, Object>) copy(token);
    }
  }

  // The slot's last kept partial, a convenience: the call that kept it also
  // has it on its error.
  private void keepToken(Object entity, String slot, Map<String, Object> token, Kept kept,
      Map<String, Object> own) {
    synchronized (this.tokens) {
      kept.token = token;
      this.tokens.computeIfAbsent(entity, (k) -> new LinkedHashMap<>())
          .put(slot, new SlotToken(kept, own));
    }
  }

  /**
   * An upload session's token, which its URL alone finds again. One that is
   * `begun`, so of bytes that this call has not sent, gives way to any that is
   * there, which may hold their digest. A holder that no slot has any more is
   * let go as the next session opens.
   */
  public void keepSession(Object entity, String slot, Map<String, Object> token, boolean begun) {
    synchronized (this.tokens) {
      String url = String.valueOf(token.get("url"));
      WeakReference<Kept> found = this.open.get(url);
      Kept kept = found == null ? null : found.get();
      if (kept == null) {
        this.open.values().removeIf((held) -> held.get() == null);
        kept = new Kept();
        this.open.put(url, new WeakReference<>(kept));
      }
      Map<String, Object> own = new LinkedHashMap<>();
      for (String name : List.of("entity", "slot", "match", "completes")) {
        own.put(name, token.get(name));
      }
      keepToken(entity, slot, begun && kept.token != null ? kept.token : token, kept, own);
    }
  }

  public void dropSession(String url) {
    synchronized (this.tokens) {
      WeakReference<Kept> found = this.open.remove(url);
      Kept kept = found == null ? null : found.get();
      if (kept != null) {
        kept.token = null;
      }
    }
  }

  // A call forgets the slot's token only when it is that call's own partial.
  private void dropToken(Object entity, String slot, String part) {
    synchronized (this.tokens) {
      Map<String, SlotToken> slots = this.tokens.getOrDefault(entity, Map.of());
      SlotToken held = slots.get(slot);
      if (held != null && held.kept().token != null && part != null
          && part.equals(held.kept().token.get("part"))) {
        slots.remove(slot);
      }
    }
  }

  private static Object copy(Object val) {
    if (val instanceof Map) {
      Map<String, Object> out = new LinkedHashMap<>();
      for (Map.Entry<?, ?> e : ((Map<?, ?>) val).entrySet()) {
        out.put(String.valueOf(e.getKey()), copy(e.getValue()));
      }
      return out;
    }
    if (val instanceof List) {
      List<Object> out = new ArrayList<>();
      for (Object item : (List<?>) val) {
        out.add(copy(item));
      }
      return out;
    }
    return val;
  }

  // A plain operation that moves bytes is held to the switches too; a
  // transfer of this feature's also gets its headers. By a link, those of the
  // file are the leg's, and this request is only the one that asks for it.
  @Override
  public void preRequest(Context ctx) {
    String way = moves(ctx);
    if (way != null && Boolean.FALSE.equals(this.options.get(way))) {
      throw denied(ctx, way);
    }

    Map<String, Object> transfer = ctx.transfer;
    if (!mine(transfer) || ctx.spec == null) {
      return;
    }

    Map<String, Object> headers = ctx.spec.headers;
    Object session = transfer.get("session");
    Object sent = session instanceof Map ? ((Map<String, Object>) session).get("headers") : null;
    if (sent instanceof Map) {
      for (Map.Entry<String, Object> e : ((Map<String, Object>) sent).entrySet()) {
        set(headers, e.getKey(), e.getValue());
      }
    }
    if ("link".equals(transfer.get("via"))) {
      ((Consumer<Context>) transfer.get("before")).accept(ctx);
    }
    else if ("read".equals(transfer.get("direction"))) {
      fileHeaders(transfer).forEach((name, value) -> set(headers, name, value));
    }
    else if (transfer.get("reprDigest") != null) {
      set(headers, "repr-digest", transfer.get("reprDigest"));
    }

    if (transfer.get("ifMatch") != null) {
      set(headers, "if-match", transfer.get("ifMatch"));
    }
    if (transfer.get("ifNoneMatch") != null) {
      set(headers, "if-none-match", transfer.get("ifNoneMatch"));
    }
  }

  /** What a request for a file asks of it: a part, unchanged, uncoded. */
  public Map<String, Object> fileHeaders(Map<String, Object> transfer) {
    Map<String, Object> headers = new LinkedHashMap<>();
    if (transfer.get("range") instanceof Map) {
      headers.put("range", rangeHeader((Map<String, Object>) transfer.get("range")));
    }
    if (!Boolean.FALSE.equals(this.options.get("identity"))) {
      headers.put("accept-encoding", "identity");
    }
    if (transfer.get("ifRange") != null) {
      headers.put("if-range", transfer.get("ifRange"));
    }
    return headers;
  }

  @Override
  public void preDone(Context ctx) {
    Map<String, Object> transfer = ctx.transfer;
    BinarySession.answer(transfer, ctx.result == null ? null : ctx.result.headers);
    this.sessions.done(ctx);
    if (!mine(transfer) || !"write".equals(transfer.get("direction"))
        || "link".equals(transfer.get("via"))) {
      return;
    }
    sent(transfer);
    stored(transfer, ctx.result == null ? null : ctx.result.status,
        ctx.result == null ? null : ctx.result.headers);
  }

  /** What an upload's answer says of the stored version. */
  public void stored(Map<String, Object> transfer, Integer status, Object headers) {
    Map<String, Object> info = new LinkedHashMap<>();
    info.put("status", status);
    info.put("size", transfer.get("count"));
    String etag = Response.headerValue(headers, "etag");
    if (!etag.isEmpty()) {
      info.put("etag", etag);
    }
    transfer.put("status", status);
    transfer.put("info", info);
  }

  @Override
  public byte[] bytes(Call call, Map<String, Object> opts, Map<String, Object> ctrl) {
    Map<String, Object> transfer = read(call, opts, ctrl, null, (ctx, into) -> {
      ByteArrayOutputStream out = new ByteArrayOutputStream();
      return new Sink() {
        public void write(byte[] buf, int off, int len) {
          out.write(buf, off, len);
        }

        public void commit() {
          into.put("bytes", out.toByteArray());
        }

        public void abort() {
          out.reset();
        }
      };
    }, "memory");
    Object bytes = transfer.get("bytes");
    return bytes instanceof byte[] ? (byte[]) bytes : new byte[0];
  }

  @Override
  public Map<String, Object> link(Call call, Map<String, Object> opts,
      Map<String, Object> ctrl) {
    allowed(call);
    Map<String, Object> transfer = transfer(call.slot(), call.direction(), opts, ctrl);
    indirect().show(this, call, opts, ctrl, transfer);
    return (Map<String, Object>) transfer.get("stated");
  }

  @Override
  public InputStream stream(Call call, Map<String, Object> opts, Map<String, Object> ctrl) {
    Streams plugin = (Streams) plugin(call, "stream", "stream()");
    Map<String, Object> transfer = read(call, opts, ctrl, null, null, "defer");
    record(call, transfer);
    Object chunks = transfer.remove("chunks");
    return plugin.readable(chunks instanceof InputStream
        ? reported(call, (InputStream) chunks) : InputStream.nullInputStream(), transfer);
  }

  @Override
  public Object pipe(Call call, Object sink, Map<String, Object> opts,
      Map<String, Object> ctrl) {
    Streams plugin = (Streams) plugin(call, "stream", "pipe()");
    Sink target = plugin.sink(call.entctx(), sink);
    read(call, opts, ctrl, null, (ctx, transfer) -> target, "sink");
    return call.owner();
  }

  @Override
  public Object save(Call call, Object path, Map<String, Object> opts,
      Map<String, Object> ctrl) {
    Files plugin = (Files) plugin(call, "fs", "save()");
    allowed(call);
    Map<String, Object> token = resumeFrom(call, opts);
    Object file = plugin.target(call.entctx(), path, opts);
    AutoCloseable kept = token == null ? null
        : plugin.resumePart(call.entctx(), file, token);
    try {
      Map<String, Object> asked = opts;
      Map<String, Object> resuming = null;
      if (token != null) {
        long offset = ((Number) token.get("offset")).longValue();
        asked = new LinkedHashMap<>(opts);
        asked.put("range", new LinkedHashMap<>(Map.of("start", offset,
            "length", ((Number) token.get("size")).longValue() - offset)));
        asked.put("acceptWhole", true);
        resuming = new LinkedHashMap<>();
        resuming.put("ifRange", token.get("etag"));
        resuming.put("resumeFrom", token);
      }
      read(call, asked, ctrl, resuming, (ctx, transfer) -> plugin.sink(ctx, file, opts, kept),
          "sink");
    }
    finally {
      if (kept != null) {
        try {
          kept.close();
        }
        catch (Exception err) {
          // Closed as far as it can be.
        }
      }
    }
    return call.owner();
  }

  // A save asked to continue a kept partial: its token checked against this
  // call, before any file is touched or request made.
  private Map<String, Object> resumeFrom(Call call, Map<String, Object> opts) {
    if (opts == null || opts.get("resume") == null) {
      return null;
    }
    Resumes plugin = (Resumes) plugin(call, "resume", "save() with a resume token");
    return plugin.check(call.entctx(), opts.get("resume"), call);
  }

  @Override
  public Object saveInto(Call call, Object dir, Map<String, Object> opts,
      Map<String, Object> ctrl) {
    Files plugin = (Files) plugin(call, "fs", "saveInto()");
    allowed(call);
    if (opts != null && opts.get("resume") != null) {
      throw call.entctx().makeError("binary_resume_invalid", "saveInto() takes no resume "
          + "token: resume with save() and the path the partial belongs to.");
    }
    Object into = plugin.directory(call.entctx(), dir);
    read(call, opts, ctrl, null, (ctx, transfer) -> {
      Object given = ((Map<String, Object>) transfer.get("info")).get("name");
      String name = given instanceof String ? (String) given
          : safeName(opts == null ? null : opts.get("name"));
      if (name == null) {
        throw ctx.makeError("binary_path_refused", "The server gave no usable file name, and "
            + "saveInto() was given none in its name option.");
      }
      // overwrite is the caller's say over the caller's own name only.
      Map<String, Object> own = opts;
      if (given instanceof String) {
        own = opts == null ? new LinkedHashMap<>() : new LinkedHashMap<>(opts);
        own.put("overwrite", false);
      }
      Object file;
      try {
        file = plugin.target(ctx, plugin.inside(ctx, into, name), own);
      }
      catch (SdkError err) {
        if (given instanceof String && "binary_exists".equals(err.code)) {
          throw ctx.makeError("binary_exists", "The server named the file \"" + name
              + "\", and a file of that name exists: a name the server gives never replaces "
              + "a file.");
        }
        throw err;
      }
      return plugin.sink(ctx, file, own, null);
    }, "sink");
    return call.owner();
  }

  @Override
  public Object put(Call call, Object source, Map<String, Object> opts,
      Map<String, Object> ctrl) {
    allowed(call);
    Map<String, Object> transfer = transfer(call.slot(), call.direction(), opts, ctrl);
    if (call.filed() != null) {
      indirect().write(this, call, source, opts, ctrl, transfer);
      finish(call, transfer);
      return call.owner();
    }
    long size = source instanceof BinarySourceBase ? ((BinarySourceBase) source).size()
        : source instanceof byte[] ? ((byte[]) source).length : -1;
    transfer.put("total", 0 <= size ? (Object) size : null);

    Object digest = opts == null ? null : opts.get("digest");
    if (digest != null) {
      transfer.put("reprDigest", uploadDigest(call, source, digest));
    }

    Map<String, Object> data = new LinkedHashMap<>(call.select());
    data.put("$body", source);
    call.run(data, withTransfer(ctrl, transfer));

    sent(transfer);
    finish(call, transfer);
    return call.owner();
  }

  // An upload whose body went from memory counts its bytes as sent once the
  // answer arrives, before anything records the count.
  private static void sent(Map<String, Object> transfer) {
    if (0 == ((Number) transfer.get("attempt")).intValue()) {
      transfer.put("attempt", 1);
      Object total = transfer.get("total");
      transfer.put("count", total instanceof Number ? ((Number) total).longValue() : 0L);
    }
  }

  private boolean mine(Map<String, Object> transfer) {
    return transfer != null && transfer.get("tick") instanceof Tick
        && ((Tick) transfer.get("tick")).owner() == this;
  }

  private static void set(Map<String, Object> headers, String name, Object value) {
    headers.keySet().removeIf((key) -> key != null && name.equalsIgnoreCase(key));
    headers.put(name, String.valueOf(value));
  }

  private String moves(Context ctx) {
    Object response = ctx.point == null ? null : ctx.point.get("response");
    if (response instanceof Map && "raw".equals(((Map<String, Object>) response).get("kind"))
        && Boolean.TRUE.equals(((Map<String, Object>) response).get("binary"))
        && ctx.transfer != null) {
      return "read";
    }
    Object body = ctx.point == null ? null : ctx.point.get("body");
    if ((body instanceof Map && "raw".equals(((Map<String, Object>) body).get("kind"))
        && Boolean.TRUE.equals(((Map<String, Object>) body).get("binary")))
        || (ctx.sources != null && !ctx.sources.isEmpty())) {
      return "write";
    }
    return null;
  }

  public static SdkError denied(Context ctx, String way) {
    return ctx.makeError("binary_denied", "This SDK's binary feature is set not to "
        + ("read".equals(way) ? "download" : "upload") + " bytes (option " + way + ": false).");
  }

  private void allowed(Call call) {
    if (Boolean.FALSE.equals(this.options.get(call.direction()))) {
      throw denied(call.entctx(), call.direction());
    }
  }

  /** An active plugin, or the refusal of what needs it. */
  public Plugin plugin(Call call, String name, String what) {
    Plugin plugin = this.plugins.get(name);
    if (plugin == null) {
      throw call.entctx().makeError("binary_feature_inactive", what + " needs the binary "
          + "feature's " + name + " plugin, which this SDK does not have active.");
    }
    return plugin;
  }

  /** A transfer record of this feature's. */
  public Map<String, Object> transfer(String slot, String direction, Map<String, Object> opts,
      Map<String, Object> ctrl) {
    Map<String, Object> transfer = new LinkedHashMap<>();
    transfer.put("slot", slot);
    transfer.put("direction", direction);
    transfer.put("count", 0L);
    transfer.put("attempt", 0);
    for (String key : List.of("ifMatch", "ifNoneMatch")) {
      if (opts != null && opts.get(key) instanceof String) {
        transfer.put(key, opts.get(key));
      }
    }
    if ("read".equals(direction)) {
      transfer.put("ready", (Transfer.Ready) (ctx, method, ask) ->
          ready(ctx, transfer, method, ask));
    }
    Object progress = ctrl == null ? null : ctrl.get("progress");
    transfer.put("tick", new Tick(transfer,
        progress instanceof Consumer ? (Consumer<Map<String, Object>>) progress : null));
    return transfer;
  }

  /**
   * The API answers for a file that is still to be made with status 202 and a
   * time to wait. A GET is then sent again, after `idle` at the latest, and in
   * one call fewer times than `attempts`.
   */
  public Object ready(Context ctx, Map<String, Object> transfer, String method,
      Supplier<Object> ask) {
    long attempts = BinarySession.option(this.options.get("attempts"), BinarySession.ATTEMPTS);
    for (;;) {
      Object answer = ask.get();
      long wait = 202 != FeatureOptions.fresStatus(answer) || !"GET".equalsIgnoreCase(method) ? -1
          : Media.retryAfterMs(Response.headerValue(Struct.getprop(answer, "headers"),
              "retry-after"), System.currentTimeMillis());
      Object before = transfer.get("waits");
      int waits = 1 + (before instanceof Number ? ((Number) before).intValue() : 0);
      if (wait < 0 || attempts <= waits) {
        return answer;
      }
      transfer.put("waits", waits);
      Fetcher.release(answer);
      pause(ctx, wait, ctx.ctrl.signal);
    }
  }

  /** Waits as long as an answer asks, after `idle` at the latest. */
  public void pause(Context ctx, long wait, Future<?> signal) {
    long idle = Transfer.limits(ctx)[1];
    long ms = Math.min(0 < idle ? Math.min(wait, idle) : wait, Integer.MAX_VALUE);
    if (FeatureOptions.fwait(null, signal == null ? null : Map.of("signal", signal), (int) ms)) {
      throw ctx.makeError("request_aborted", "request aborted");
    }
  }

  private static Map<String, Object> withTransfer(Map<String, Object> ctrl,
      Map<String, Object> transfer) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (ctrl != null) {
      out.putAll(ctrl);
    }
    out.put("transfer", transfer);
    return out;
  }

  private Map<String, Object> read(Call call, Map<String, Object> opts,
      Map<String, Object> ctrl, Map<String, Object> resuming, SinkMaker sink, String mode) {
    allowed(call);
    Object range = opts == null ? null : opts.get("range");
    if (range != null && !validRange(range)) {
      throw call.entctx().makeError("binary_range_invalid", "A range is { start, length } "
          + "or { last }, in whole bytes, with length and last at least 1.");
    }
    Map<String, Object> transfer = transfer(call.slot(), call.direction(), opts, ctrl);
    if (range != null) {
      transfer.put("range", new LinkedHashMap<>((Map<String, Object>) range));
    }
    if (resuming != null) {
      transfer.putAll(resuming);
    }
    transfer.put("acceptWhole", opts != null && Boolean.TRUE.equals(opts.get("acceptWhole")));
    transfer.put("keepPartial", opts != null && Boolean.TRUE.equals(opts.get("keepPartial")));
    // A stream is handed to the caller: its operation records the exchange,
    // not the reading.
    if ("defer".equals(mode)) {
      transfer.put("streamed", true);
    }
    transfer.put("receive", (BiConsumer<Context, Response>) (ctx, response) ->
        receive(ctx, response, transfer, sink, mode));

    if (call.filed() != null) {
      indirect().read(this, call, opts, ctrl, transfer);
    }
    else {
      call.run(call.select(), withTransfer(ctrl, transfer));
    }

    if (!"defer".equals(mode)) {
      finish(call, transfer);
    }
    return transfer;
  }

  // The record first, so the last report sees it.
  private void finish(Call call, Map<String, Object> transfer) {
    record(call, transfer);
    ((Tick) transfer.get("tick")).accept(true);
  }

  private void record(Call call, Map<String, Object> transfer) {
    Object info = transfer.get("info");
    if (info instanceof Map) {
      this.infos.computeIfAbsent(call.owner(), (k) -> new LinkedHashMap<>())
          .put(call.slot(), (Map<String, Object>) info);
    }
  }

  private void receive(Context ctx, Response response, Map<String, Object> transfer,
      SinkMaker sink, String mode) {
    Expect expect;
    try {
      expect = expect(ctx, response, transfer, mode);
    }
    catch (RuntimeException err) {
      cancelBody(response);
      throw err;
    }

    if ("defer".equals(mode) || sink == null) {
      transfer.put("chunks", verified(ctx, response, transfer, expect));
      return;
    }

    Sink out;
    try {
      out = sink.make(ctx, transfer);
    }
    catch (RuntimeException err) {
      cancelBody(response);
      throw err;
    }

    // A sink that can be kept is resumed through, where the plugin is.
    if (this.plugins.get("resume") instanceof Resumes && out instanceof PartSink) {
      ((Resumes) this.plugins.get("resume")).receive(resumeEnv(ctx, transfer), ctx, response,
          transfer, expect, (PartSink) out);
      return;
    }
    InputStream chunks = verified(ctx, response, transfer, expect);
    try {
      byte[] buf = new byte[CHUNK];
      for (int n = chunks.read(buf); 0 <= n; n = chunks.read(buf)) {
        out.write(buf, 0, n);
      }
      out.commit();
    }
    catch (IOException err) {
      out.abort();
      close(chunks);
      throw new UncheckedIOException(err);
    }
    catch (RuntimeException err) {
      out.abort();
      close(chunks);
      throw err;
    }
  }

  // Built per call from the call's context, so a transfer record never holds
  // the entity.
  private ResumeEnv resumeEnv(Context ctx, Map<String, Object> transfer) {
    Digests digests = this.plugins.get("digest") instanceof Digests
        ? (Digests) this.plugins.get("digest") : null;
    Far far = transfer.get("owner") instanceof Far ? (Far) transfer.get("owner") : null;
    Object owner = far == null ? ctx.entity : far;
    String slot = String.valueOf(transfer.get("slot"));
    return new ResumeEnv(this.options, digests != null,
        (algorithm) -> digests == null ? null : digests.hasher(algorithm),
        (c, response, t) -> expect(c, response, t, "sink"),
        BinaryFeature::offeredDigest, BinaryFeature::bodyOf, BinaryFeature::cancelBody,
        far != null ? "link" : ctx.entity == null ? null : ctx.entity.getName(),
        far == null ? null : far.url(),
        ctx.match == null ? new LinkedHashMap<>() : (Map<String, Object>) copy(ctx.match),
        (token) -> keepToken(owner, slot, token, new Kept(), Map.of()),
        (part) -> dropToken(owner, slot, part));
  }

  // The checks an answer must pass before a byte of it is taken, and what
  // its body must then add up to.
  private Expect expect(Context ctx, Response response, Map<String, Object> transfer,
      String mode) {
    Object headers = response == null ? null : response.headers;
    int status = response == null ? -1 : response.status;
    Map<String, Object> info = new LinkedHashMap<>();
    info.put("status", status);
    transfer.put("status", status);
    transfer.put("info", info);

    // Only a 200, or a 206 to a range, carries the file; any other answer is
    // its status's error, before a sink exists.
    if (200 != status && 206 != status) {
      SdkError failed = ctx.makeError("request_status", "request: " + status + ": "
          + (response == null || response.statusText == null ? "" : response.statusText));
      failed.status = status;
      throw failed;
    }

    String type = Transfer.answeredFile(ctx, headers,
        !Boolean.FALSE.equals(this.options.get("identity")), (String) transfer.get("media"));
    boolean encoded = !Transfer.contentCoding(headers).isEmpty();
    info.put("type", type);

    String etag = Response.headerValue(headers, "etag");
    if (!etag.isEmpty()) {
      info.put("etag", etag);
    }
    String name = dispositionName(Response.headerValue(headers, "content-disposition"));
    if (name != null) {
      info.put("name", name);
    }

    long stated = encoded ? -1 : Transfer.headerInteger(headers, "content-length");
    if (Transfer.UNFIT == stated) {
      throw ctx.makeError("binary_too_large", "response: body declares a length that does not "
          + "fit a safe integer");
    }
    Long declared = stated < 0 ? null : Long.valueOf(stated);
    Long length = declared;

    Map<String, Object> range = (Map<String, Object>) transfer.get("range");
    if (206 == status) {
      long[] answered = Transfer.contentRange(Response.headerValue(headers, "content-range"));
      if (!Transfer.rangeAnswered(range, answered)) {
        throw transfer.get("resumeFrom") != null ? ctx.makeError("binary_resume_invalid",
            "The resume token does not fit this download: the server answered a range other "
            + "than the rest of the file.") : ctx.makeError("binary_truncated", range == null
            ? "The server answered part of a file where the whole was asked for."
            : "The server answered a range other than the one asked for ("
                + rangeHeader(range).replace("bytes=", "") + ").");
      }
      length = answered[1] - answered[0] + 1;
      Map<String, Object> got = new LinkedHashMap<>();
      got.put("start", answered[0]);
      got.put("end", answered[1]);
      if (0 <= answered[2]) {
        got.put("total", answered[2]);
        info.put("size", answered[2]);
      }
      info.put("range", got);
    }
    else if (range != null && !Boolean.TRUE.equals(transfer.get("acceptWhole"))) {
      throw ctx.makeError("binary_range_ignored", "The server answered the whole file where a "
          + "range was asked for; pass acceptWhole: true to take it.");
    }
    else if (declared != null) {
      info.put("size", declared);
    }

    transfer.put("total", length);

    boolean memory = "memory".equals(mode);
    long max = Transfer.numericOption(Option.option(ctx, Option.OPTION.get("limit.buffer")),
        Transfer.numericOption(Option.walk(Schema.optspec(), Option.path("limit.buffer")),
            16777216L));
    if (memory && length != null && length > max) {
      throw ctx.makeError("binary_too_large", "response: body of " + length
          + " bytes exceeds " + Option.path("limit.buffer") + " (" + max + " bytes)");
    }

    // Of the whole file: what its link states, and a Repr-Digest.
    boolean whole = 200 == status;
    String[] named = whole ? (String[]) transfer.get("digest") : null;
    if (named == null) {
      named = offeredDigest(Response.headerValue(headers, "content-digest"));
    }
    if (named == null && whole) {
      named = offeredDigest(Response.headerValue(headers, "repr-digest"));
    }
    // Both digest fields cover the coded bytes (RFC 9530), and a coded answer
    // reaches the SDK decoded: neither can be compared.
    String[] digest = encoded ? null : named;
    if (digest != null && digest[1] == null) {
      throw ctx.makeError("binary_digest_mismatch", "The server's " + digest[0]
          + " digest is not a base64 value.");
    }
    boolean require = Boolean.TRUE.equals(this.options.get("requireDigest"));
    // A resume's partial answer: the plugin asks for a digest of the whole file.
    boolean resuming = 206 == status && transfer.get("resumeFrom") != null;
    if (digest == null && require && !resuming) {
      throw ctx.makeError("binary_digest_required", encoded ? "The server answered a coded "
          + "file, whose digest cannot be verified, and this SDK requires one (option "
          + optionPath("requireDigest") + ")." : "The server offered no SHA-256 or SHA-512 "
          + "digest, and this SDK requires one (option " + optionPath("requireDigest") + ").");
    }
    if (encoded && named != null && named[1] != null) {
      Map<String, Object> coded = new LinkedHashMap<>();
      coded.put("algorithm", named[0]);
      coded.put("verified", false);
      coded.put("reason", "coded");
      info.put("digest", coded);
    }
    if (digest != null) {
      if (this.plugins.get("digest") == null && require) {
        throw ctx.makeError("binary_feature_inactive", "A digest cannot be verified without the "
            + "binary feature's digest plugin, which this SDK does not have active.");
      }
      Map<String, Object> verified = new LinkedHashMap<>();
      verified.put("algorithm", digest[0]);
      verified.put("verified", false);
      info.put("digest", verified);
    }

    Long cap = memory ? Long.valueOf(max) : length == null
        ? Long.valueOf(Transfer.numericOption(this.options.get("maxBytes"), 1073741824L)) : null;
    return new Expect(length, cap, memory ? Option.path("limit.buffer") : optionPath("maxBytes"),
        this.plugins.get("digest") == null ? null : digest, encoded);
  }

  // The body's chunks, counted and hashed as they pass; the last read fails
  // when the count or the digest is not what the answer declared, and a read
  // after the caller's signal fails request_aborted.
  private InputStream verified(Context ctx, Response response, Map<String, Object> transfer,
      Expect expect) {
    Hasher hasher = expect.digest() == null ? null
        : ((Digests) this.plugins.get("digest")).hasher(expect.digest()[0]);
    InputStream body = bodyOf(response);
    Tick tick = (Tick) transfer.get("tick");
    Control ctrl = ctx.ctrl;
    transfer.put("attempt", ((Number) transfer.get("attempt")).intValue() + 1);
    transfer.put("count", 0L);

    return new InputStream() {
      private boolean done = false;

      @Override
      public int read() throws IOException {
        byte[] one = new byte[1];
        int n = read(one, 0, 1);
        return n < 0 ? -1 : one[0] & 0xff;
      }

      @Override
      public int read(byte[] buf, int off, int len) throws IOException {
        if (this.done) {
          return -1;
        }
        int n;
        try {
          n = body.read(buf, off, len);
        }
        catch (IOException | RuntimeException err) {
          this.done = true;
          BinaryFeature.close(body);
          throw Transfer.bodyFailure(ctx, err,
              ((Number) transfer.get("count")).longValue(), expect.length());
        }
        if (n < 0) {
          this.done = true;
          close();
          finished();
          return -1;
        }
        long count = ((Number) transfer.get("count")).longValue() + n;
        transfer.put("count", count);
        SdkError more = Transfer.lengthFailure(ctx, count, expect.length(), false);
        if (more != null) {
          fail(more);
        }
        if (expect.cap() != null && expect.cap() < count) {
          fail(ctx.makeError("binary_too_large", "response: body is longer than "
              + expect.capName() + " (" + expect.cap() + " bytes)"));
        }
        if (hasher != null) {
          hasher.update(buf, off, n);
        }
        tick.accept(false);
        if (ctrl != null && ctrl.cancelled()) {
          fail(ctx.makeError("request_aborted", "The request was cancelled."));
        }
        return n;
      }

      private void fail(SdkError err) {
        this.done = true;
        BinaryFeature.close(body);
        throw err;
      }

      private void finished() {
        SdkError shortOf = Transfer.lengthFailure(ctx,
            ((Number) transfer.get("count")).longValue(), expect.length(), true);
        if (shortOf != null) {
          throw shortOf;
        }
        if (hasher != null) {
          if (!hasher.digest().equals(expect.digest()[1])) {
            throw ctx.makeError("binary_digest_mismatch", "The file does not match its "
                + expect.digest()[0] + " digest.");
          }
          ((Map<String, Object>) ((Map<String, Object>) transfer.get("info")).get("digest"))
              .put("verified", true);
        }
      }

      @Override
      public void close() {
        BinaryFeature.close(body);
      }
    };
  }

  // Every chunk of a response body: from its reader where it has one.
  private static InputStream bodyOf(Response response) {
    Object stream = response == null ? null : response.stream;
    if (stream instanceof InputStream) {
      return (InputStream) stream;
    }
    Object body = response == null ? null : response.body;
    if (body instanceof InputStream) {
      return (InputStream) body;
    }
    if (body instanceof byte[]) {
      return new java.io.ByteArrayInputStream((byte[]) body);
    }
    return new java.io.ByteArrayInputStream(body == null ? new byte[0]
        : String.valueOf(body).getBytes(StandardCharsets.UTF_8));
  }

  private static void cancelBody(Response response) {
    if (response != null) {
      close(response.stream);
      if (response.body != response.stream) {
        close(response.body);
      }
    }
  }

  private static void close(Object body) {
    if (body instanceof Closeable) {
      try {
        ((Closeable) body).close();
      }
      catch (IOException e) {
        // Nothing more is read from it either way.
      }
    }
  }

  private String uploadDigest(Call call, Object source, Object algorithm) {
    Digests plugin = (Digests) plugin(call, "digest", "put() with a digest");
    Context ctx = call.entctx();
    if (!DIGESTS.contains(algorithm)) {
      throw ctx.makeError("binary_source_refused", "A digest is sha-256 or sha-512.");
    }
    BinarySourceBase src = source instanceof BinarySourceBase ? (BinarySourceBase) source
        : source instanceof byte[] || source instanceof String
            ? ctx.client.binary.bytes(source) : null;
    if (src == null || !src.replayable()) {
      throw ctx.makeError("binary_source_refused", "A digest is sent only for a source that can "
          + "be read twice: bytes or a file.");
    }
    Hasher hasher = plugin.hasher((String) algorithm);
    try (InputStream in = src.open(ctx)) {
      byte[] buf = new byte[CHUNK];
      for (int n = in.read(buf); 0 <= n; n = in.read(buf)) {
        hasher.update(buf, 0, n);
      }
    }
    catch (IOException err) {
      throw new UncheckedIOException(err);
    }
    return algorithm + "=:" + hasher.digest() + ":";
  }

  // Controls (C0, C1), line and paragraph separators, format characters (the
  // bidirectional and zero-width ones among them), and the characters a file
  // system reserves.
  private static final Pattern UNSAFE_NAME =
      Pattern.compile("[\\u0000-\\u001f\\u007f-\\u009f\\u2028\\u2029\\p{Cf}:*?\"<>|]");

  // The name a server gives a file, made safe to join to a directory: its base
  // name, without control or reserved characters, never a dotfile, `.` or `..`.
  public static String safeName(Object name) {
    if (!(name instanceof String)) {
      return null;
    }
    String text = (String) name;
    int cut = Math.max(text.lastIndexOf('/'), text.lastIndexOf('\\'));
    String base = UNSAFE_NAME.matcher(text.substring(cut + 1)).replaceAll("")
        .replaceAll("^\\.+", "")
        .replaceAll("[. ]+$", "");
    if (base.replaceAll("(?U)[\\s.]", "").isEmpty()) {
      return null;
    }
    if (Pattern.compile("^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\\.|$)", Pattern.CASE_INSENSITIVE)
        .matcher(base).find()) {
      base = "_" + base;
    }
    return Binary.cutUtf8(base, 255);
  }

  // The parameters after a Content-Disposition type, by lowercased name: each
  // value a token or a quoted string, so a quoted value never holds a
  // parameter. The first of a repeated name counts.
  public static Map<String, String> dispositionParams(String header) {
    Map<String, String> params = new LinkedHashMap<>();
    int at = header.indexOf(';');
    while (0 <= at) {
      int eq = header.indexOf('=', at + 1);
      int semi = header.indexOf(';', at + 1);
      if (eq < 0) {
        break;
      }
      if (0 <= semi && semi < eq) {
        at = semi;
        continue;
      }
      String name = header.substring(at + 1, eq).trim().toLowerCase(java.util.Locale.ROOT);
      int i = eq + 1;
      while (i < header.length() && (' ' == header.charAt(i) || '\t' == header.charAt(i))) {
        i++;
      }
      StringBuilder value = new StringBuilder();
      if (i < header.length() && '"' == header.charAt(i)) {
        for (i++; i < header.length() && '"' != header.charAt(i); i++) {
          if ('\\' == header.charAt(i) && i + 1 < header.length()) {
            i++;
          }
          value.append(header.charAt(i));
        }
        at = header.indexOf(';', i);
      }
      else {
        at = header.indexOf(';', i);
        value.append(header.substring(Math.min(i, header.length()),
            at < 0 ? header.length() : at).trim());
      }
      params.putIfAbsent(name, value.toString());
    }
    return params;
  }

  // RFC 6266: an extended `filename*` wins over a plain `filename`.
  public static String dispositionName(String header) {
    Map<String, String> params = dispositionParams(header);
    Matcher ext = Pattern.compile("^utf-8'[^']*'(.*)$", Pattern.CASE_INSENSITIVE)
        .matcher(params.getOrDefault("filename*", ""));
    if (ext.matches()) {
      String decoded = percentDecode(ext.group(1));
      if (decoded != null) {
        return safeName(decoded);
      }
    }
    return safeName(params.get("filename"));
  }

  // Strict UTF-8: a bad escape or a byte sequence that is not UTF-8 is null.
  private static String percentDecode(String text) {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    for (int i = 0; i < text.length(); i++) {
      char c = text.charAt(i);
      if ('%' == c) {
        if (text.length() < i + 3 || !text.substring(i + 1, i + 3).matches("[0-9A-Fa-f]{2}")) {
          return null;
        }
        out.write(Integer.parseInt(text.substring(i + 1, i + 3), 16));
        i += 2;
      }
      else {
        out.writeBytes(String.valueOf(c).getBytes(StandardCharsets.UTF_8));
      }
    }
    try {
      return StandardCharsets.UTF_8.newDecoder()
          .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
          .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
          .decode(java.nio.ByteBuffer.wrap(out.toByteArray())).toString();
    }
    catch (java.nio.charset.CharacterCodingException e) {
      return null;
    }
  }

  private static final Pattern DIGEST_VALUE = Pattern.compile(
      "^:(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):$");

  // Digest fields: the strongest SHA-2 digest offered, as { algorithm, base64 }.
  // An offered SHA-2 value that is not `:<base64>:` fails closed: it is
  // answered as { algorithm, null }, never as no digest. The last of a
  // repeated key counts.
  public static String[] offeredDigest(String header) {
    Map<String, String> found = new LinkedHashMap<>();
    for (String item : header.split(",")) {
      Matcher m = Pattern.compile("^\\s*([a-z0-9-]+)\\s*=\\s*(.*?)\\s*$",
          Pattern.CASE_INSENSITIVE).matcher(item);
      if (m.matches()) {
        found.put(m.group(1).toLowerCase(java.util.Locale.ROOT), m.group(2));
      }
    }
    for (String algorithm : DIGESTS) {
      if (found.containsKey(algorithm) && !DIGEST_VALUE.matcher(found.get(algorithm)).matches()) {
        return new String[] {algorithm, null};
      }
    }
    for (String algorithm : DIGESTS) {
      if (found.containsKey(algorithm)) {
        String value = found.get(algorithm);
        return new String[] {algorithm, value.substring(1, value.length() - 1)};
      }
    }
    return null;
  }

  // A stream's read failure, once coded, is the SDK's error with its prefix.
  private static InputStream reported(Call call, InputStream chunks) {
    String prefix = "ProjectNameSDK: " + call.op() + ": ";
    return new InputStream() {
      @Override
      public int read() throws IOException {
        byte[] one = new byte[1];
        int n = read(one, 0, 1);
        return n < 0 ? -1 : one[0] & 0xff;
      }

      @Override
      public int read(byte[] buf, int off, int len) throws IOException {
        try {
          return chunks.read(buf, off, len);
        }
        catch (SdkError err) {
          if (!err.msg.startsWith(prefix)) {
            err.msg = prefix + err.msg;
          }
          throw err;
        }
      }

      @Override
      public void close() throws IOException {
        chunks.close();
      }
    };
  }

  private static String rangeHeader(Map<String, Object> range) {
    if (range.get("last") != null) {
      return "bytes=-" + ((Number) range.get("last")).longValue();
    }
    long start = ((Number) range.get("start")).longValue();
    return "bytes=" + start + "-" + (start + ((Number) range.get("length")).longValue() - 1);
  }

  private static boolean whole(Object n, long min) {
    if (n instanceof Integer || n instanceof Long || n instanceof Short) {
      return min <= ((Number) n).longValue();
    }
    if (n instanceof Double || n instanceof Float) {
      double d = ((Number) n).doubleValue();
      return Math.floor(d) == d && Math.abs(d) <= 9007199254740991d && min <= d;
    }
    return false;
  }

  private static boolean validRange(Object given) {
    if (!(given instanceof Map)) {
      return false;
    }
    Map<String, Object> range = (Map<String, Object>) given;
    return (whole(range.get("last"), 1) && range.get("start") == null
        && range.get("length") == null)
        || (whole(range.get("start"), 0) && whole(range.get("length"), 1)
            && range.get("last") == null && ((Number) range.get("start")).doubleValue()
                <= 9007199254740991d - ((Number) range.get("length")).doubleValue() + 1);
  }
}
