package JAVAPACKAGE.feature.binary;

import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.WeakHashMap;
import java.util.concurrent.Future;
import java.util.regex.Pattern;
import java.util.stream.Stream;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Heard;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.Binary;
import JAVAPACKAGE.utility.BodyPlan;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.PrepareHeaders;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;

/**
 * An upload session's driver: send() is a loop that reads the offset and
 * appends from it in chunks, whichever way the session is reached. An
 * entity's own operations reach one, each request one run of the pipeline;
 * the dialect's plugin, read from the feature's plugin table, says what goes
 * on the wire.
 */
@SuppressWarnings({"unchecked"})
public final class BinarySession {

  private static final Map<String, String> PLUGIN = Map.of("tus", "session-tus",
      "ietf", "session-rufh", "graph", "session-graph", "google", "session-google");

  /** The dialect of an upload whose session is an entity of numbered parts. */
  public static final String PARTS = "parts";

  private static final long CHUNK = 8388608;

  public static final long ATTEMPTS = 5;

  public static final String TOKEN = "session";

  // The least a server may hold an append to while more than that is left.
  private static final long APPEND_FLOOR = 1024;

  private static final long SAFE = 9007199254740991L;

  public static final Pattern DIGEST = Pattern.compile("^[A-Za-z0-9+/]{43}=$");

  // The codes of what the SDK itself refuses, which no second try mends.
  private static final Pattern REFUSAL = Pattern.compile("^(?:binary|cost|fetch|hmac|spec|url)_.*");

  public static final String PARTS_PLUGIN = "session-parts";

  // What the path of a value holds before a name, where the value is a header's.
  public static final String HEADER = "header:";

  // The refusals that say how long to wait before another request.
  private static final List<Integer> WAITED = List.of(429, 503);

  /**
   * What the SDK knows of one session, kept for as long as its entity
   * instance lives: where the create said it is, and how far it has gone.
   */
  public static class State {
    public String location;
    public String origin;
    public Long size;
    public Long offset;
    public String sha256;
    public boolean resumed;
    public Integer refused;
    // Of an upload in parts: its record's key, the arguments that found the record, and
    // what of the body that opened it another operation requires as well.
    public String of;
    public Map<String, Object> given;
    public Map<String, Object> sent;
    // The size of each part but the last, and what the completion lists of each.
    public Long part;
    public List<Object> parts;
    // Whether the upload is complete, and the record of another entity that send()
    // resolved to. The entity itself is none: a weak map's value must not hold its key.
    public boolean answered;
    public SdkEntity answer;
  }

  /**
   * Where a session says it is. An offset is `own` where the SDK counted it,
   * which says nothing of a lost answer.
   */
  public record Read(long offset, Long size, Long limit, Boolean complete, boolean own) {}

  /**
   * What an append's answer says of the session: its offset, as a dialect
   * reads it; its refusal as `err`, and as `after` the time that the refusal
   * asks to wait.
   */
  public record Said(long offset, Boolean complete, RuntimeException err, String after) {}

  /** How the loop reaches a session. */
  public interface Way {
    Context ctx();

    /** The call that the loop runs for, as its messages name it. */
    String call();

    /** Whether the dialect says when an upload is complete. */
    boolean signals();

    /** Each append but the last is a multiple of this, and none is over most(). */
    default long grain() {
      return 1;
    }

    default long most() {
      return Long.MAX_VALUE;
    }

    /** False where the dialect has no empty append. */
    default boolean empty() {
      return true;
    }

    /** The size of each append but the last, or null where the way has no say in it. */
    default Long cut(long size, long chunk) {
      return null;
    }

    Read offset();

    Said append(Cursor cursor, long offset, long length, boolean last);

    /** Told of each offset that the loop goes on from. */
    default void keep(State state) {}
  }

  private final BinaryFeature feature;
  private final Map<Object, State> states = Collections.synchronizedMap(new WeakHashMap<>());

  public BinarySession(BinaryFeature feature) {
    this.feature = feature;
  }

  /** The plugin that speaks a dialect, null for one that this SDK does not know. */
  public static String plugin(Object dialect) {
    return dialect instanceof String ? PLUGIN.get(dialect) : null;
  }

  private State state(Object entity) {
    synchronized (this.states) {
      return this.states.computeIfAbsent(entity, (k) -> new State());
    }
  }

  private State keep(Object entity, State state) {
    this.states.put(entity, state);
    return state;
  }

  // An upload in parts counts for itself, and its plugin says of which record.
  private State stateOf(SdkEntity entity, Context ctx, Map<String, Object> def, String what) {
    State state = state(entity);
    return !PARTS.equals(def.get("dialect")) ? state
        : keep(entity, spoken(ctx, def, what, BinaryFeature.Parts.class).counted(entity, ctx, state));
  }

  /** The three calls of one session entity instance. */
  public BinaryDelegate.Session driver(SdkEntity entity, Context entctx, Map<String, Object> def) {
    return new BinaryDelegate.Session() {
      public Object send(Object source, Map<String, Object> opts, Map<String, Object> ctrl) {
        return BinarySession.this.send(entity, entctx, def, source, opts, ctrl);
      }

      public Map<String, Object> token() {
        return BinarySession.this.token(entity, entctx, def);
      }

      public SdkEntity resume(Object token) {
        return BinarySession.this.resume(entity, entctx, def, token);
      }
    };
  }

  // The record a session transfer's answer leaves for the driver.
  public static void answer(Map<String, Object> transfer, Map<String, Object> headers) {
    Object session = transfer == null ? null : transfer.get("session");
    if (!(session instanceof Map)) {
      return;
    }
    ((Map<String, Object>) session).put("answer", headerMap(headers));
  }

  /** An answer's headers, their names in lower case. */
  public static Map<String, String> headerMap(Object headers) {
    Map<String, String> out = new LinkedHashMap<>();
    asMap(headers).forEach((name, value) -> {
      if (name != null && value != null) {
        out.put(name.toLowerCase(Locale.ROOT), String.valueOf(value));
      }
    });
    return out;
  }

  /** The value at a path of an answer: in its record, or among its headers. */
  public static Object valueAt(Object path, Object record, Object headers) {
    String text = path instanceof String ? (String) path : "";
    if (text.startsWith(HEADER)) {
      String value = Response.headerValue(headers, text.substring(HEADER.length()));
      return value.isEmpty() ? null : value;
    }
    Object at = text.isEmpty() ? null : record;
    for (String name : text.split("\\.", -1)) {
      at = Struct.getprop(at, name, null);
    }
    return at;
  }

  public static String keyHeader(Context ctx) {
    Object name = Option.featureOption(ctx, "idempotency", "header");
    return name instanceof String && !"".equals(name) ? (String) name : "Idempotency-Key";
  }

  /**
   * What the caller's control says to a call that the SDK makes for another one:
   * all but what is that one's own, such as its idempotency key.
   */
  public static Map<String, Object> innerCtrl(Context ctx, Map<String, Object> ctrl) {
    Map<String, Object> passed = new LinkedHashMap<>();
    if (ctrl != null) {
      passed.putAll(ctrl);
    }
    passed.keySet().removeAll(List.of("accept", "explain", "progress", "transfer", "heard"));
    Map<String, Object> named = Plain.nameMap(passed.get("headers"));
    if (named != null) {
      Map<String, Object> headers = new LinkedHashMap<>(named);
      PrepareHeaders.dropHeaders(headers, List.of(keyHeader(ctx)));
      passed.put("headers", headers);
    }
    return passed;
  }

  /** An instance with an entity's record and match, which a call changes in its place. */
  public static SdkEntity copyOf(SdkEntity entity) {
    SdkEntity copy = (SdkEntity) entity.make();
    copy.hold(Struct.clone(entity.heldData()), Struct.clone(entity.heldMatch()));
    return copy;
  }

  /** Whether an error is a refusal of the SDK's own. */
  public static boolean refusal(RuntimeException err) {
    return err instanceof SdkError && REFUSAL.matcher(String.valueOf(((SdkError) err).code)).matches();
  }

  // A call that is one of a loop's says what it was answered, and a create of a
  // session entity where the session is.
  public void done(Context ctx) {
    Heard heard = ctx.ctrl == null ? null : ctx.ctrl.heard;
    if (heard != null) {
      heard.sent = ctx.out.get("fetchdef") != null;
      heard.status = ctx.result == null ? -1 : ctx.result.status;
      heard.record = ctx.result == null ? null : ctx.result.resdata;
      heard.headers = headerMap(ctx.response == null ? null : ctx.response.headers);
    }
    if (ctx.op == null || !(ctx.entity instanceof BinaryDelegate.SessionEntity)
        || ctx.result == null || !ctx.result.ok || ctx.spec == null) {
      return;
    }
    if (PARTS.equals(Struct.getpath(ctx.config,
        List.of("entity", ctx.entity.getName(), "session", "dialect")))) {
      BinaryFeature.Parts parts = (BinaryFeature.Parts) this.feature.plugin(PARTS_PLUGIN);
      if (parts != null) {
        keep(ctx.entity, parts.found(ctx, state(ctx.entity)));
      }
      return;
    }
    if (!"create".equals(ctx.op.name)) {
      return;
    }
    State state = state(ctx.entity);
    String location = Response.headerValue(ctx.result.headers, "location");
    try {
      URI from = new URI(ctx.spec.url);
      state.origin = Transfer.origin(from);
      if (!location.isEmpty()) {
        URI at = Fetcher.resolveLocation(from, location);
        state.location = at.toString();
        // The session keeps this URL, so its mask outlives the call that met it.
        if (!Transfer.origin(at).equals(state.origin)) {
          capability(ctx, Map.of("url", state.location));
        }
      }
    }
    catch (Exception err) {
      // No session URL to keep.
    }
  }

  public static boolean whole(Object n) {
    if (n instanceof Integer || n instanceof Long || n instanceof Short) {
      long v = ((Number) n).longValue();
      return 0 <= v && v <= SAFE;
    }
    if (n instanceof Double || n instanceof Float) {
      double d = ((Number) n).doubleValue();
      return Math.floor(d) == d && 0 <= d && d <= SAFE;
    }
    return false;
  }

  private static boolean scalar(Object value) {
    return value == null || value instanceof String || value instanceof Number
        || value instanceof Boolean;
  }

  // `sent` says that the file's last bytes went to the session before.
  private static SdkError gone(Context ctx, int status, boolean sent) {
    SdkError err = ctx.makeError("binary_session_expired", "The upload session is gone (HTTP "
        + status + "): it expired or was abandoned; open a new one." + (!sent ? "" : " The last "
        + "bytes of the file had been sent to it, so the file may have arrived."));
    err.status = status;
    return err;
  }

  public static SdkError conflict(Context ctx, String why) {
    SdkError err = ctx.makeError("binary_session_conflict", "The session " + why + ".");
    err.status = 409;
    return err;
  }

  public static SdkError unfit(Context ctx) {
    return conflict(ctx, "answered no offset that can be read, or an offset or a length that "
        + "does not fit a safe integer");
  }

  static SdkError spent(Context ctx) {
    return ctx.makeError("binary_source_spent", "A stream source is read once: an append that "
        + "failed after its bytes left cannot be sent again. Send a source that can be read "
        + "again (bytes or a file) to resume.");
  }

  // The URL is on an origin the entity's operations go to: the client's base,
  // or a server that one of them declares.
  private static boolean ownOrigin(Context ctx, String entity, String url) {
    List<Object> origins = new ArrayList<>();
    for (Object op : asMap(Struct.getpath(ctx.config, List.of("entity", entity, "op"))).values()) {
      for (Object point : asList(Struct.getprop(op, "points"))) {
        for (Object server : asList(Struct.getprop(point, "servers"))) {
          origins.add(Origin.serverUrl(ctx, server).url());
        }
      }
    }
    Map<String, Object> link = new LinkedHashMap<>();
    link.put("origins", origins);
    return Origin.apiOrigin(ctx, url, link);
  }

  private static List<Object> asList(Object value) {
    return value instanceof List ? (List<Object>) value : List.of();
  }

  // The API's own origin, or a host the hosts option names.
  private static boolean reachable(Context ctx, boolean own, URI url) {
    return own || Transfer.hostListed(ctx, url);
  }

  private static MessageDigest sha256() {
    try {
      return MessageDigest.getInstance("SHA-256");
    }
    catch (Exception err) {
      return null;
    }
  }

  private static MessageDigest copy(MessageDigest hash) {
    try {
      return (MessageDigest) hash.clone();
    }
    catch (CloneNotSupportedException err) {
      throw new IllegalStateException("SHA-256 cannot be copied");
    }
  }

  public Map<String, Object> token(SdkEntity entity, Context ctx, Map<String, Object> def) {
    State state = stateOf(entity, ctx, def, "token()");
    if (PARTS.equals(def.get("dialect"))) {
      BinaryFeature.PartsToken kept =
          spoken(ctx, def, "token()", BinaryFeature.Parts.class).token(entity, ctx, state);
      registerKey(ctx, kept.key());
      Map<String, Object> token = new LinkedHashMap<>();
      token.put("binary$", TOKEN);
      token.put("entity", entity.getName());
      token.put("dialect", PARTS);
      token.putAll(kept.token());
      return token;
    }
    Map<String, Object> record = asMap(entity.data());
    Map<String, Object> match = new LinkedHashMap<>();
    if (record.get("id") != null) {
      match.put("id", record.get("id"));
    }
    match.putAll(asMap(entity.match()));
    // resume() takes no list and no map in a token's match.
    match.values().removeIf((val) -> !scalar(val));
    Map<String, Object> token = new LinkedHashMap<>();
    token.put("binary$", TOKEN);
    token.put("entity", entity.getName());
    token.put("dialect", def.get("dialect"));
    token.put("match", match);
    Object size = whole(state.size) ? state.size : whole(record.get("size"))
        ? ((Number) record.get("size")).longValue() : null;
    synchronized (state) {
      token.put("offset", whole(state.offset) ? state.offset : 0L);
      if (size != null) {
        token.put("size", size);
      }
      if (state.location != null) {
        token.put("url", state.location);
      }
      if (state.sha256 != null && whole(state.offset)) {
        token.put("sha256", state.sha256);
      }
    }
    if (state.refused != null) {
      token.put("refused", state.refused);
    }
    capability(ctx, token);
    return token;
  }

  public SdkEntity resume(SdkEntity entity, Context ctx, Map<String, Object> def, Object given) {
    if (!(given instanceof Map) || !TOKEN.equals(((Map<String, Object>) given).get("binary$"))) {
      throw invalid(ctx, "is not an upload session's");
    }
    Map<String, Object> token = (Map<String, Object>) given;
    if (token.containsKey("slot")) {
      throw invalid(ctx, "is a binary slot's: give it to the slot's put() as its resume option");
    }
    if (!entity.getName().equals(token.get("entity"))
        || !String.valueOf(def.get("dialect")).equals(token.get("dialect"))) {
      throw invalid(ctx, "is for another entity or dialect");
    }
    Object match = token.get("match");
    if (!(match instanceof Map)
        || !((Map<String, Object>) match).values().stream().allMatch(BinarySession::scalar)) {
      throw invalid(ctx, "names no record");
    }
    Object size = token.get("size");
    if (!whole(token.get("offset")) || (size != null && !whole(size))) {
      throw invalid(ctx, "holds no whole offset and size");
    }
    long offset = ((Number) token.get("offset")).longValue();
    if (size != null && ((Number) size).longValue() < offset) {
      throw invalid(ctx, "holds an offset past its size");
    }
    Object sha = token.get("sha256");
    if (sha != null && !(sha instanceof String && DIGEST.matcher((String) sha).matches())) {
      throw invalid(ctx, "holds a digest that is not a SHA-256 value");
    }
    if (token.get("refused") != null) {
      throw invalid(ctx, "is of an upload that was refused: open a new one");
    }
    if (PARTS.equals(def.get("dialect"))) {
      BinaryFeature.PartsResumed found = spoken(ctx, def, "resume()", BinaryFeature.Parts.class)
          .resume(entity, ctx, token, (why) -> invalid(ctx, why));
      registerKey(ctx, found.key());
      keep(found.next(), found.state());
      return found.next();
    }
    URI url = null;
    if (token.get("url") != null) {
      try {
        url = token.get("url") instanceof String ? new URI((String) token.get("url")) : null;
      }
      catch (Exception err) {
        url = null;
      }
      String scheme = url == null || url.getScheme() == null ? ""
          : url.getScheme().toLowerCase(Locale.ROOT);
      if (url == null || !("http".equals(scheme) || "https".equals(scheme))
          || url.getHost() == null) {
        throw invalid(ctx, "holds a session URL that is not http or https");
      }
      if (url.getRawUserInfo() != null) {
        throw invalid(ctx, "holds a session URL with credentials in it");
      }
      if (!reachable(ctx, ownOrigin(ctx, entity.getName(), url.toString()), url)) {
        throw invalid(ctx, "holds a session URL on an origin this client does not reach");
      }
    }
    capability(ctx, token);

    SdkEntity next = (SdkEntity) entity.make();
    next.match(new LinkedHashMap<>((Map<String, Object>) match));
    next.data(new LinkedHashMap<>((Map<String, Object>) match));
    State state = state(next);
    state.offset = offset;
    state.size = size == null ? null : ((Number) size).longValue();
    state.sha256 = (String) sha;
    state.location = url == null ? null : url.toString();
    state.origin = url == null ? null : Transfer.origin(url);
    state.resumed = true;
    return next;
  }

  private static SdkError invalid(Context ctx, String why) {
    return ctx.makeError("binary_resume_invalid", "The resume token " + why + ".");
  }

  public Object send(SdkEntity entity, Context ctx, Map<String, Object> def, Object source,
      Map<String, Object> opts, Map<String, Object> ctrl) {
    boolean parts = PARTS.equals(def.get("dialect"));
    Class<? extends BinaryFeature.Plugin> kind =
        parts ? BinaryFeature.Parts.class : BinaryFeature.Dialect.class;
    BinaryFeature.Plugin dialect = spoken(ctx, def, "send()", kind);
    if (Boolean.FALSE.equals(this.feature.options().get("write"))) {
      throw BinaryFeature.denied(ctx, "write");
    }

    State state = stateOf(entity, ctx, def, "send()");
    origins(ctx, state);

    BinarySourceBase src = Binary.asSource(source);
    if (src == null) {
      throw ctx.makeError("binary_source_refused", "send() takes bytes, a String or a source "
          + "built by client.binary.");
    }
    if (state.answered) {
      new Cursor(src).release();
      return state.answer == null ? entity : state.answer;
    }
    Map<String, Object> transfer = this.feature.transfer("", "write", null, ctrl);
    Way way = parts ? ((BinaryFeature.Parts) dialect).way(new BinaryFeature.Sending(this.feature,
            entity, ctx, state, src, transfer, ctrl))
        : new EntityWay(this.feature, entity, ctx, def, (BinaryFeature.Dialect) dialect, ctrl);
    drive(way, state, src, transfer, opts, ctrl);
    ((BodyPlan.Tick) transfer.get("tick")).accept(true);
    return state.answer == null ? entity : state.answer;
  }

  private <P extends BinaryFeature.Plugin> P spoken(Context ctx, Map<String, Object> def,
      String what, Class<P> kind) {
    String name = PARTS.equals(def.get("dialect")) ? PARTS_PLUGIN : plugin(def.get("dialect"));
    Object found = name == null ? null : this.feature.plugin(name);
    if (!kind.isInstance(found)) {
      throw ctx.makeError("binary_feature_inactive", what + " needs the binary feature's "
          + (name == null ? "session" : name) + " plugin, which this SDK does not have active.");
    }
    return kind.cast(found);
  }

  /** Sends a source to a session, however it is reached, and lets the source go. */
  public void drive(Way way, State state, BinarySourceBase source, Map<String, Object> transfer,
      Map<String, Object> opts, Map<String, Object> ctrl) {
    Cursor cursor = new Cursor(source);
    try {
      new Loop(way, state, cursor, transfer, ctrl).send(opts);
    }
    finally {
      cursor.release();
    }
  }

  public static long option(Object value, long fallback) {
    long n = Transfer.numericOption(value, fallback);
    return n < 1 ? fallback : n;
  }

  private static Future<?> signal(Map<String, Object> ctrl) {
    Object signal = ctrl == null ? null : ctrl.get("signal");
    return signal instanceof Future ? (Future<?>) signal : null;
  }

  // One send(): the offset it holds, the furthest it sent, the furthest the
  // server acknowledged, and the failures and rewinds counted.
  private final class Loop {
    private final Way way;
    private final Context ctx;
    private final State state;
    private final Cursor cursor;
    // The whole upload's: what it has moved is what was acknowledged.
    private final Map<String, Object> transfer;
    private final Map<String, Object> ctrl;
    private final boolean signals;
    private long attempts;
    private long size;
    private long offset;
    private long acked;
    private long sent;
    private int attempt = 1;
    private long failures = 0;
    private long rewinds = 0;
    private boolean complete = false;
    // Whether the session may hold the file's last bytes: they were sent to it.
    private boolean tail;

    Loop(Way way, State state, Cursor cursor, Map<String, Object> transfer,
        Map<String, Object> ctrl) {
      this.way = way;
      this.ctx = way.ctx();
      this.state = state;
      this.cursor = cursor;
      this.transfer = transfer;
      this.ctrl = ctrl;
      this.signals = way.signals();
      this.tail = state.size != null && 1 <= state.size && state.size.equals(state.offset);
    }

    private Read read() {
      try {
        return this.way.offset();
      }
      catch (SdkError err) {
        throw 404 == err.status || 410 == err.status ? gone(this.ctx, err.status, this.tail) : err;
      }
    }

    void send(Map<String, Object> opts) {
      if (this.state.refused != null) {
        throw conflict(this.ctx, "ended with HTTP " + this.state.refused + " and takes no more "
            + "bytes: open a new one");
      }
      Map<String, Object> options = asMap(feature.options().get("session"));
      this.attempts = option(options.get("attempts"), ATTEMPTS);
      long chunk = option(opts == null ? null : opts.get("chunk"),
          option(options.get("chunk"), CHUNK));

      Read first = read();
      this.size = sizeOf(opts == null ? null : opts.get("size"), first);
      if (this.size < first.offset()) {
        throw conflict(this.ctx, "answered an offset past the size of the upload");
      }
      if (first.limit() != null) {
        long limit = first.limit();
        if (limit < APPEND_FLOOR && limit < this.size - first.offset()) {
          throw conflict(this.ctx, "limits an append to " + limit + " bytes, below the least "
              + "this SDK sends (" + APPEND_FLOOR + ")");
        }
        chunk = Math.min(chunk, limit);
      }
      long grain = this.way.grain();
      chunk = Math.min(chunk, this.way.most());
      Long cut = this.way.cut(this.size, chunk);
      chunk = cut != null ? cut : Math.max(grain, chunk - chunk % grain);
      this.state.size = this.size;

      verify(this.ctx, this.state, this.cursor, first.offset());
      this.cursor.checkEmpty(this.ctx, signal(this.ctrl));
      this.way.keep(this.state);

      this.offset = first.offset();
      this.acked = this.offset;
      this.sent = this.offset;
      judge(first.complete());

      RuntimeException refusal = null;
      while (!this.complete) {
        long length = Math.min(chunk, this.size - this.offset);
        if (0 == length && !this.way.empty()) {
          throw refusal != null ? refusal
              : conflict(this.ctx, "holds the whole file and has not completed it");
        }
        long end = this.offset + length;
        boolean last = end == this.size;
        boolean before = this.tail;
        this.tail = this.tail || last;
        this.sent = Math.max(this.sent, end);
        Said said = this.way.append(this.cursor, this.offset, length, last);
        if (said.err() != null) {
          refusal = refused(said, before);
          continue;
        }

        long moved = said.offset();
        Boolean confirms = said.complete();
        // An answer that says only whether the upload is complete took the whole append.
        if (-1 == moved && !last && confirms != null) {
          moved = end;
        }
        if (-1 == moved) {
          if (!(this.signals && last)) {
            throw conflict(this.ctx, "answered an append without the offset it reached");
          }
          if (!Boolean.TRUE.equals(confirms)) {
            confirmed();
            break;
          }
          moved = this.size;
        }
        long was = this.offset;
        settle(stated(moved));
        if (Boolean.TRUE.equals(confirms)) {
          judge(true);
        }
        if (last && this.offset == this.size) {
          if (!this.signals || !Boolean.FALSE.equals(confirms)) {
            this.complete = true;
          }
          else {
            confirmed();
          }
        }
        else if (this.offset <= was) {
          this.failures++;
          this.attempt++;
          if (this.attempts <= this.failures) {
            throw conflict(this.ctx, "took no bytes of an append, more often than the attempts "
                + "option allows");
          }
          continue;
        }
        else {
          this.failures = 0;
        }
        counted();
        ((BodyPlan.Tick) this.transfer.get("tick")).accept(false);
      }
      counted();
    }

    private void counted() {
      this.transfer.put("count", this.offset);
      this.transfer.put("total", this.size);
      this.transfer.put("attempt", this.attempt);
    }

    // The size that the caller, the source and the session agree on.
    private long sizeOf(Object asked, Read first) {
      long given = this.cursor.source.size();
      List<Long> known = Stream.of(asked, 0 <= given ? (Object) given : null, this.state.size,
          first.size()).filter(BinarySession::whole).map((n) -> ((Number) n).longValue()).toList();
      if (known.isEmpty()) {
        throw this.ctx.makeError("binary_source_refused", this.way.call() + " needs the size of "
            + "what it sends: give a source that knows it, or the size option.");
      }
      if (1 < known.stream().distinct().count()) {
        throw this.state.resumed
            ? this.ctx.makeError("binary_resume_invalid", "The source is not the file the "
                + "session holds: their sizes differ.")
            : this.ctx.makeError("binary_source_refused", "The source's size, the size option "
                + "and the session's size do not agree.");
      }
      return known.get(0);
    }

    // After a refused append: the error it ends with, or the offset is read
    // again and what is left goes on from there. Returns the server's refusal,
    // null for a failure of another kind.
    private RuntimeException refused(Said said, boolean before) {
      RuntimeException err = said.err();
      String code = err instanceof SdkError ? ((SdkError) err).code : null;
      Future<?> signal = signal(this.ctrl);
      if ("request_aborted".equals(code) || (signal != null && signal.isDone())) {
        throw err;
      }
      int status = err instanceof SdkError ? ((SdkError) err).status : -1;
      // The upload is whole, and what it was for refused it: no append changes that.
      if (400 <= status && Boolean.TRUE.equals(said.complete())) {
        this.state.refused = status;
        throw err;
      }
      if (404 == status || 410 == status) {
        throw gone(this.ctx, status, before);
      }
      if (!this.cursor.again(this.offset)) {
        this.cursor.failed = true;
        throw "binary_source_spent".equals(code) ? err : spent(this.ctx);
      }
      this.failures++;
      this.attempt++;
      if (this.attempts <= this.failures) {
        throw err;
      }
      pause(status, said.after());
      reread();
      return 400 <= status ? err : null;
    }

    // The time that a refusal names passes before the session is asked again, by
    // a request that fails at once where the call was given up on.
    private void pause(int status, String after) {
      long ms = WAITED.contains(status)
          ? Media.retryAfterMs(after == null ? "" : after, System.currentTimeMillis()) : -1;
      if (ms < 0) {
        return;
      }
      try {
        feature.pause(this.ctx, ms, signal(this.ctrl));
      }
      catch (SdkError err) {
        // The request that comes next says so.
      }
    }

    // An offset the server states: whole, within what was sent and the
    // size; one behind what it acknowledged is a rewind, which no later
    // success forgives.
    private long stated(long told) {
      if (Transfer.UNFIT == told) {
        throw unfit(this.ctx);
      }
      if (told < 0 || this.size < told || Math.max(this.sent, this.acked) < told) {
        throw conflict(this.ctx, "answered an offset past the bytes sent or the size of the "
            + "upload");
      }
      if (told < this.acked) {
        this.rewinds++;
        if (this.attempts <= this.rewinds) {
          throw conflict(this.ctx, "moved its offset back behind bytes it had acknowledged, "
              + "more often than the attempts option allows");
        }
      }
      this.acked = Math.max(this.acked, told);
      return told;
    }

    private void settle(long at) {
      String digest = this.cursor.settled(this.ctx, at);
      this.offset = at;
      synchronized (this.state) {
        this.state.offset = at;
        this.state.sha256 = digest;
      }
      this.way.keep(this.state);
    }

    // The server's word completes an upload at its last byte, and refuses one before it.
    private void judge(Boolean said) {
      boolean done = Boolean.TRUE.equals(said);
      if (done && this.offset < this.size) {
        throw conflict(this.ctx, "marked the upload complete before its last byte");
      }
      this.complete = this.offset == this.size && (!this.signals || done);
    }

    private void reread() {
      Read again = read();
      settle(stated(again.offset()));
      judge(again.complete());
      this.tail = this.offset == this.size || (again.own() && this.tail);
    }

    private void confirmed() {
      reread();
      if (!this.complete) {
        throw conflict(this.ctx, "did not confirm the upload complete");
      }
    }
  }

  // A source that can be read from its start must begin with the bytes the
  // session already holds, as far as a digest of them was kept.
  private static void verify(Context ctx, State state, Cursor cursor, long offset) {
    MessageDigest hash = sha256();
    cursor.prefix = hash == null ? null : new Prefix(hash);
    if (cursor.prefix != null && state.sha256 != null && state.offset != null
        && cursor.replayable()) {
      if (!cursor.prefix.settle(ctx, cursor, state.offset)
          || !state.sha256.equals(cursor.prefix.digest())) {
        throw ctx.makeError("binary_resume_invalid", "The source is not the file the session "
            + "holds: its first " + state.offset + " bytes differ.");
      }
    }
    String digest = cursor.settled(ctx, offset);
    synchronized (state) {
      state.offset = offset;
      state.sha256 = digest;
    }
  }

  // A session URL is a capability and no request follows it. One on another
  // origin refuses the session unless the hosts option names its host.
  private static void origins(Context ctx, State state) {
    if (state.location == null) {
      return;
    }
    boolean ok;
    try {
      URI url = new URI(state.location);
      ok = reachable(ctx, Transfer.origin(url).equals(state.origin), url);
    }
    catch (Exception err) {
      ok = false;
    }
    if (!ok) {
      throw ctx.makeError("binary_redirect_refused", "The upload session is on another "
          + "origin, which no append reaches unless the binary feature's hosts option names it.");
    }
  }

  private static void registerKey(Context ctx, Object key) {
    Map<String, Object> match = new LinkedHashMap<>();
    match.put("key", key);
    capability(ctx, Map.of("match", match));
  }

  private static void capability(Context ctx, Map<String, Object> token) {
    if (ctx == null || ctx.utility == null || ctx.utility.cleanAdd == null) {
      return;
    }
    if (token.get("url") != null) {
      for (String form : Transfer.capabilityForms(ctx, URI.create((String) token.get("url")))) {
        ctx.utility.cleanAdd.apply(ctx, form);
      }
    }
    for (Object value : asMap(token.get("match")).values()) {
      if (value instanceof String) {
        ctx.utility.cleanAdd.apply(ctx, value);
      }
    }
  }

  private static Map<String, Object> asMap(Object value) {
    return value instanceof Map ? (Map<String, Object>) value : new LinkedHashMap<>();
  }

  // A session reached by its entity's own operations, each request one run of
  // the pipeline.
  private static final class EntityWay implements Way {
    private final BinaryFeature feature;
    private final SdkEntity entity;
    private final Context ctx;
    private final Map<String, Object> def;
    private final BinaryFeature.Dialect dialect;
    private final Map<String, Object> ctrl;

    EntityWay(BinaryFeature feature, SdkEntity entity, Context ctx, Map<String, Object> def,
        BinaryFeature.Dialect dialect, Map<String, Object> ctrl) {
      this.feature = feature;
      this.entity = entity;
      this.ctx = ctx;
      this.def = def;
      this.dialect = dialect;
      this.ctrl = ctrl;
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
      return this.dialect.signals();
    }

    @Override
    public Read offset() {
      Map<String, Object> transfer = transfer("offset", this.dialect.offsetHeaders());
      run("offset", new LinkedHashMap<>(), transfer);
      Map<String, String> answer = answerOf(transfer);
      Map<String, Object> record = asMap(this.entity.data());
      long told = this.dialect.offsetOf(answer);
      long stated = this.dialect.sizeOf(answer);
      if (Transfer.UNFIT == told || Transfer.UNFIT == stated) {
        throw unfit(this.ctx);
      }
      long offset = 0 <= told ? told
          : whole(record.get("offset")) ? ((Number) record.get("offset")).longValue() : 0;
      Long size = 0 <= stated ? (Long) stated
          : whole(record.get("size")) ? (Long) ((Number) record.get("size")).longValue() : null;
      long limit = this.dialect.limitOf(answer);
      return new Read(offset, size, 0 < limit ? (Long) limit : null,
          signals() ? this.dialect.completeOf(answer) : null, false);
    }

    @Override
    public Said append(Cursor cursor, long offset, long length, boolean last) {
      Map<String, Object> transfer = transfer("append",
          this.dialect.appendHeaders(offset, length, last));
      transfer.put("total", length);
      Map<String, Object> data = new LinkedHashMap<>();
      data.put(Media.RAW_BODY, cursor.slice(offset, length));
      RuntimeException err = null;
      try {
        run("append", data, transfer);
      }
      catch (RuntimeException thrown) {
        err = thrown;
      }
      Map<String, String> answer = answerOf(transfer);
      return new Said(this.dialect.offsetOf(answer),
          signals() ? this.dialect.completeOf(answer) : null, err, answer.get("retry-after"));
    }

    // The caller's control for one run of an operation, less its progress,
    // which only send() reports to.
    private void run(String phase, Map<String, Object> arg, Map<String, Object> transfer) {
      Map<String, Object> passed = new LinkedHashMap<>();
      if (this.ctrl != null) {
        passed.putAll(this.ctrl);
      }
      passed.remove("progress");
      passed.put("transfer", transfer);
      BinaryDelegate.run(this.entity, String.valueOf(this.def.get(phase)), arg, passed);
    }

    private Map<String, Object> transfer(String phase, Map<String, String> headers) {
      Map<String, Object> transfer = this.feature.transfer("", "write", null, null);
      Map<String, Object> session = new LinkedHashMap<>();
      session.put("dialect", this.dialect.dialect());
      session.put("phase", phase);
      session.put("headers", headers);
      transfer.put("session", session);
      return transfer;
    }

    private static Map<String, String> answerOf(Map<String, Object> transfer) {
      Object answer = asMap(transfer.get("session")).get("answer");
      return answer instanceof Map ? (Map<String, String>) answer : new LinkedHashMap<>();
    }
  }

  // A running SHA-256 of a source's bytes from its start: `base` holds the
  // bytes the server has acknowledged, `run` those read in order beyond them.
  static final class Prefix {
    private MessageDigest base;
    private MessageDigest run;
    long at = 0;
    private long runAt = 0;

    Prefix(MessageDigest hash) {
      this.base = hash;
      this.run = copy(hash);
    }

    void feed(long at, byte[] buf, int off, int len) {
      if (at <= this.runAt && this.runAt < at + len) {
        int skip = (int) (this.runAt - at);
        this.run.update(buf, off + skip, len - skip);
        this.runAt = at + len;
      }
    }

    // The digest moves to a stated offset; false when the bytes up to it
    // cannot be read again.
    boolean settle(Context ctx, Cursor cursor, long offset) {
      if (offset == this.at) {
        this.run = copy(this.base);
        this.runAt = offset;
        return true;
      }
      if (offset != this.runAt) {
        if (!cursor.replayable()) {
          return false;
        }
        long from = offset < this.at ? 0 : this.at;
        this.run = 0 == from ? sha256() : copy(this.base);
        this.runAt = from;
        if (this.runAt < offset) {
          try (InputStream in = cursor.source.openAt(ctx, from)) {
            byte[] buf = new byte[65536];
            while (this.runAt < offset) {
              int n = in.read(buf, 0, (int) Math.min(buf.length, offset - this.runAt));
              if (n < 0) {
                break;
              }
              this.run.update(buf, 0, n);
              this.runAt += n;
            }
          }
          catch (IOException err) {
            return false;
          }
        }
        if (offset != this.runAt) {
          return false;
        }
      }
      this.base = copy(this.run);
      this.at = offset;
      return true;
    }

    String digest() {
      return Base64.getEncoder().encodeToString(copy(this.base).digest());
    }
  }

  // The bytes of a source from an offset, one attempt each. A source that
  // can be read again opens there afresh; a stream is read once, by every
  // slice in turn, and is spent the moment a slice it fed fails. What a
  // transport still reads of a closed slice, after its answer, counts for nothing.
  public static final class Cursor {
    public final BinarySourceBase source;
    // Each takes every byte once and in order, however often it is read.
    public final List<BinaryFeature.Hasher> taps = new ArrayList<>();
    Prefix prefix;
    boolean failed = false;
    private InputStream reader;
    private long at = 0;
    private long tapped = 0;
    private byte[] held;
    private long heldAt = 0;

    Cursor(BinarySourceBase source) {
      this.source = source;
    }

    public boolean replayable() {
      return this.source.replayable();
    }

    public BinarySourceBase slice(long start, long length) {
      return new Slice(this, start, length);
    }

    /** The bytes of one append, which are kept until those of another are asked for. */
    public byte[] hold(Context ctx, long start, long length) {
      if (this.held != null && start == this.heldAt && length == this.held.length) {
        synchronized (this) {
          if (this.prefix != null) {
            this.prefix.feed(start, this.held, 0, this.held.length);
          }
        }
        return this.held;
      }
      this.held = null;
      byte[] bytes = new byte[Math.toIntExact(length)];
      if (0 < length) {
        try (InputStream in = read(ctx, start, length)) {
          in.readNBytes(bytes, 0, bytes.length);
        }
        catch (IOException err) {
          throw new java.io.UncheckedIOException(err.getMessage(), err);
        }
      }
      this.held = bytes;
      this.heldAt = start;
      return bytes;
    }

    /** Whether an append from this offset can be made again. */
    public boolean again(long at) {
      return replayable() || (this.held != null
          && (at == this.heldAt || at == this.heldAt + this.held.length));
    }

    /** The digest of the bytes before an offset, for as long as one can be kept. */
    public synchronized String settled(Context ctx, long at) {
      if (this.prefix != null && !this.prefix.settle(ctx, this, at)) {
        this.prefix = null;
      }
      return this.prefix == null ? null : this.prefix.digest();
    }

    private synchronized void feed(long at, byte[] buf, int off, int len) {
      if (this.prefix != null) {
        this.prefix.feed(at, buf, off, len);
      }
      if (at <= this.tapped && this.tapped < at + len) {
        int skip = (int) (this.tapped - at);
        this.taps.forEach((tap) -> tap.update(buf, off + skip, len - skip));
        this.tapped = at + len;
      }
    }

    synchronized InputStream read(Context ctx, long start, long length) {
      Cursor cursor = this;
      InputStream in;
      if (replayable()) {
        in = this.source.openAt(ctx, start);
      }
      else {
        if (this.reader == null && !this.failed) {
          this.reader = this.source.openAt(ctx, start);
          this.at = start;
        }
        if (this.failed || start != this.at) {
          throw spent(ctx);
        }
        in = this.reader;
      }
      boolean replay = replayable();
      return new InputStream() {
        private long left = length;
        private long pos = start;
        private boolean closed = false;

        @Override
        public int read() throws IOException {
          byte[] one = new byte[1];
          int n = read(one, 0, 1);
          return n < 0 ? -1 : one[0] & 0xff;
        }

        @Override
        public int read(byte[] buf, int off, int len) throws IOException {
          if (this.left <= 0) {
            return -1;
          }
          if (0 == len) {
            return 0;
          }
          int n = in.read(buf, off, (int) Math.min(len, this.left));
          synchronized (cursor) {
            if (this.closed) {
              throw new IOException("closed");
            }
            if (n < 0) {
              throw ctx.makeError("binary_source_refused", "The source ended " + this.left
                  + " bytes before the size the session was given.");
            }
            cursor.feed(this.pos, buf, off, n);
            this.pos += n;
            this.left -= n;
            if (!replay) {
              cursor.at += n;
            }
          }
          return n;
        }

        @Override
        public void close() throws IOException {
          synchronized (cursor) {
            this.closed = true;
          }
          if (replay) {
            in.close();
          }
        }
      };
    }

    // No append reads a source that declares no bytes: what it gives is seen here.
    void checkEmpty(Context ctx, Future<?> signal) {
      if (0 != this.source.size()) {
        return;
      }
      BodyPlan plan = new BodyPlan(List.of(this.source), null);
      try {
        Transfer.readOut(ctx, plan.open(ctx), signal);
      }
      finally {
        plan.release();
      }
      this.reader = replayable() ? null : InputStream.nullInputStream();
    }

    // The caller's source is let go: its reader closed, then the source's own release.
    void release() {
      InputStream held = this.reader;
      this.reader = null;
      this.failed = true;
      try {
        if (held != null) {
          held.close();
        }
      }
      catch (IOException | RuntimeException err) {
        // Released as far as it can be.
      }
      try {
        this.source.release();
      }
      catch (RuntimeException err) {
        // Released as far as it can be.
      }
    }
  }

  // One append's share of a source. It has no release of its own, so the end
  // of one append's body never lets the caller's stream go.
  static final class Slice extends BinarySourceBase {
    private final Cursor cursor;
    private final long start;
    private final long length;

    Slice(Cursor cursor, long start, long length) {
      super("bytes", cursor.source.name, cursor.source.type);
      this.cursor = cursor;
      this.start = start;
      this.length = length;
    }

    @Override
    public long size() {
      return this.length;
    }

    @Override
    public boolean replayable() {
      return this.cursor.replayable();
    }

    @Override
    public InputStream open(Context ctx) {
      return this.cursor.read(ctx, this.start, this.length);
    }
  }
}
