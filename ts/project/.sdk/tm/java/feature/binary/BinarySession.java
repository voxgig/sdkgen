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
import java.util.function.Consumer;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.BinarySource;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.Binary;
import JAVAPACKAGE.utility.BodyPlan;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;

/**
 * An upload session's driver: send() is a loop over the entity's own
 * operations, reading the offset and appending from it in chunks, each one
 * run of the pipeline; the dialect's plugin, read from the feature's plugin
 * table, says what goes on the wire.
 */
@SuppressWarnings({"unchecked"})
public final class BinarySession {

  private static final Map<String, String> PLUGIN = Map.of("tus", "session-tus",
      "ietf", "session-rufh");

  private static final long CHUNK = 8388608;

  private static final long ATTEMPTS = 5;

  private static final long PROGRESS_INTERVAL = 100;

  private static final String TOKEN = "session";

  // The least a server may hold an append to while more than that is left.
  private static final long APPEND_FLOOR = 1024;

  private static final long SAFE = 9007199254740991L;

  private static final Pattern DIGEST = Pattern.compile("^[A-Za-z0-9+/]{43}=$");

  // What the SDK knows of one session, kept for as long as its entity
  // instance lives: where the create said it is, and how far it has gone.
  private static final class State {
    String location;
    String origin;
    Long size;
    Long offset;
    String sha256;
    boolean resumed;
    Integer refused;
  }

  private record Read(long offset, Long size, Long limit, Boolean complete) {}

  private final BinaryFeature feature;
  private final Map<Object, State> states = Collections.synchronizedMap(new WeakHashMap<>());

  public BinarySession(BinaryFeature feature) {
    this.feature = feature;
  }

  private State state(Object entity) {
    synchronized (this.states) {
      return this.states.computeIfAbsent(entity, (k) -> new State());
    }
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
    Map<String, String> out = new LinkedHashMap<>();
    if (headers != null) {
      for (Map.Entry<String, Object> e : headers.entrySet()) {
        if (e.getKey() != null && e.getValue() != null) {
          out.put(e.getKey().toLowerCase(java.util.Locale.ROOT), String.valueOf(e.getValue()));
        }
      }
    }
    ((Map<String, Object>) session).put("answer", out);
  }

  // A create of a session entity says where the session is.
  public void done(Context ctx) {
    if (ctx.op == null || !"create".equals(ctx.op.name)
        || !(ctx.entity instanceof BinaryDelegate.SessionEntity) || ctx.result == null
        || !ctx.result.ok || ctx.spec == null) {
      return;
    }
    State state = state(ctx.entity);
    String location = JAVAPACKAGE.core.Response.headerValue(ctx.result.headers, "location");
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

  static boolean whole(Object n) {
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

  private static SdkError gone(Context ctx, int status) {
    SdkError err = ctx.makeError("binary_session_expired", "The upload session is gone (HTTP "
        + status + "): it expired or was abandoned; open a new one.");
    err.status = status;
    return err;
  }

  private static SdkError conflict(Context ctx, String why) {
    SdkError err = ctx.makeError("binary_session_conflict", "The session " + why + ".");
    err.status = 409;
    return err;
  }

  private static SdkError unfit(Context ctx) {
    return conflict(ctx, "answered an offset or a length that does not fit a safe integer");
  }

  static SdkError spent(Context ctx) {
    return ctx.makeError("binary_source_spent", "A stream source is read once: an append that "
        + "failed after its bytes left cannot be sent again. Send a source that can be read "
        + "again (bytes or a file) to resume.");
  }

  // The last append's answer completes an IETF session unless it says
  // Upload-Complete ?0: one that states the whole size and leaves the field
  // out is taken as complete, as the reference does.
  private static boolean lastAnswerCompletes(boolean signals, Boolean confirms) {
    return !signals || !Boolean.FALSE.equals(confirms);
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
    if (own) {
      return true;
    }
    List<String> hosts = Transfer.hosts(ctx);
    String host = String.valueOf(url.getHost()).toLowerCase(java.util.Locale.ROOT);
    return hosts.contains(host) || (0 <= url.getPort() && hosts.contains(host + ":"
        + url.getPort()));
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
    State state = state(entity);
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
    token.put("offset", whole(state.offset) ? state.offset : 0L);
    Object size = whole(state.size) ? state.size : whole(record.get("size"))
        ? ((Number) record.get("size")).longValue() : null;
    if (size != null) {
      token.put("size", size);
    }
    if (state.location != null) {
      token.put("url", state.location);
    }
    if (state.sha256 != null && whole(state.offset)) {
      token.put("sha256", state.sha256);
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
    URI url = null;
    if (token.get("url") != null) {
      try {
        url = token.get("url") instanceof String ? new URI((String) token.get("url")) : null;
      }
      catch (Exception err) {
        url = null;
      }
      String scheme = url == null || url.getScheme() == null ? ""
          : url.getScheme().toLowerCase(java.util.Locale.ROOT);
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
    String name = PLUGIN.get(String.valueOf(def.get("dialect")));
    Object found = name == null ? null : this.feature.plugin(name);
    if (!(found instanceof BinaryFeature.Dialect)) {
      throw ctx.makeError("binary_feature_inactive", "send() needs the binary feature's "
          + (name == null ? "session" : name) + " plugin, which this SDK does not have active.");
    }
    BinaryFeature.Dialect dialect = (BinaryFeature.Dialect) found;
    if (Boolean.FALSE.equals(this.feature.options().get("write"))) {
      throw BinaryFeature.denied(ctx, "write");
    }

    State state = state(entity);
    origins(ctx, state);

    BinarySourceBase src = source instanceof BinarySourceBase ? (BinarySourceBase) source
        : Binary.isBytes(source) || source instanceof String
            ? new BinarySource(Binary.toBytes(source), null, null) : null;
    if (src == null) {
      throw ctx.makeError("binary_source_refused", "send() takes bytes, a String or a source "
          + "built by client.binary.");
    }
    Cursor cursor = new Cursor(src);
    try {
      return run(entity, ctx, def, dialect, state, cursor, opts, ctrl);
    }
    finally {
      cursor.release();
    }
  }

  private static long option(Object value, long fallback) {
    long n = Transfer.numericOption(value, fallback);
    return n < 1 ? fallback : n;
  }

  private static Future<?> signal(Map<String, Object> ctrl) {
    Object signal = ctrl == null ? null : ctrl.get("signal");
    return signal instanceof Future ? (Future<?>) signal : null;
  }

  private static boolean aborted(Map<String, Object> ctrl) {
    Future<?> signal = signal(ctrl);
    return signal != null && signal.isDone();
  }

  private Object run(SdkEntity entity, Context ctx, Map<String, Object> def,
      BinaryFeature.Dialect dialect, State state, Cursor cursor, Map<String, Object> opts,
      Map<String, Object> ctrl) {
    if (state.refused != null) {
      throw conflict(ctx, "ended with HTTP " + state.refused + " and takes no more bytes: open "
          + "a new one");
    }
    Map<String, Object> options = asMap(this.feature.options().get("session"));
    long attempts = option(options.get("attempts"), ATTEMPTS);
    long chunk = option(opts == null ? null : opts.get("chunk"),
        option(options.get("chunk"), CHUNK));
    boolean signals = dialect.signals();

    Object given = ctrl == null ? null : ctrl.get("progress");
    Consumer<Map<String, Object>> progress = given instanceof Consumer
        ? (Consumer<Map<String, Object>>) given : null;
    long[] last = {0};
    int[] attempt = {1};
    // A report to the caller never changes the upload it reports on.
    Reporter report = (offset, size, end) -> {
      long now = System.currentTimeMillis();
      if (progress != null && (end || PROGRESS_INTERVAL <= now - last[0])) {
        last[0] = now;
        Map<String, Object> p = new LinkedHashMap<>();
        p.put("slot", "");
        p.put("direction", "write");
        p.put("count", offset);
        p.put("total", size);
        p.put("attempt", attempt[0]);
        p.put("restarted", 1 < attempt[0]);
        try {
          progress.accept(p);
        }
        catch (RuntimeException err) {
          // Ignored.
        }
      }
    };

    Read first = offsetRead(entity, ctx, def, dialect, ctrl);
    List<Long> known = new ArrayList<>();
    Object asked = opts == null ? null : opts.get("size");
    if (whole(asked)) {
      known.add(((Number) asked).longValue());
    }
    if (0 <= cursor.source.size()) {
      known.add(cursor.source.size());
    }
    if (state.size != null) {
      known.add(state.size);
    }
    if (first.size() != null) {
      known.add(first.size());
    }
    if (known.isEmpty()) {
      throw ctx.makeError("binary_source_refused", "send() needs the size of what it sends: "
          + "give a source that knows it, or the size option.");
    }
    long size = known.get(0);
    if (known.stream().anyMatch((n) -> n != size)) {
      throw state.resumed
          ? ctx.makeError("binary_resume_invalid", "The source is not the file the session "
              + "holds: their sizes differ.")
          : ctx.makeError("binary_source_refused", "The source's size, the size option and the "
              + "session's size do not agree.");
    }
    if (size < first.offset()) {
      throw conflict(ctx, "answered an offset past the size of the upload");
    }
    if (first.limit() != null) {
      long limit = first.limit();
      if (limit < APPEND_FLOOR && limit < size - first.offset()) {
        throw conflict(ctx, "limits an append to " + limit + " bytes, below the least this "
            + "SDK sends (" + APPEND_FLOOR + ")");
      }
      chunk = Math.min(chunk, limit);
    }
    state.size = size;

    verify(ctx, state, cursor, first.offset());
    cursor.checkEmpty(ctx, signal(ctrl));

    Loop loop = new Loop(ctx, state, cursor, size, attempts, first.offset());
    loop.judge(first.complete(), signals);

    while (!loop.complete) {
      long length = Math.min(chunk, size - loop.offset);
      long end = loop.offset + length;
      boolean fin = end == size;
      loop.sent = Math.max(loop.sent, end);
      Map<String, Object> transfer = transfer(dialect, "append",
          dialect.appendHeaders(loop.offset, length, fin));
      try {
        append(entity, def, transfer, cursor, loop.offset, length, ctrl);
      }
      catch (RuntimeException err) {
        String code = err instanceof SdkError ? ((SdkError) err).code : null;
        if ("request_aborted".equals(code) || aborted(ctrl)) {
          throw err;
        }
        int status = err instanceof SdkError ? ((SdkError) err).status : -1;
        // The upload is whole, and what it was for refused it: no append changes that.
        if (400 <= status && signals
            && Boolean.TRUE.equals(dialect.completeOf(answerOf(transfer)))) {
          state.refused = status;
          throw err;
        }
        if (404 == status || 410 == status) {
          throw gone(ctx, status);
        }
        if (!cursor.replayable()) {
          cursor.failed = true;
          if ("binary_source_spent".equals(code)) {
            throw err;
          }
          throw spent(ctx);
        }
        loop.failures++;
        attempt[0]++;
        if (attempts <= loop.failures) {
          throw err;
        }
        loop.reread(offsetRead(entity, ctx, def, dialect, ctrl), signals);
        continue;
      }

      Map<String, String> answer = answerOf(transfer);
      long moved = dialect.offsetOf(answer);
      Boolean confirms = signals ? dialect.completeOf(answer) : null;
      // An answer that says only whether the upload is complete took the whole append.
      if (moved == -1 && !fin && confirms != null) {
        moved = end;
      }
      if (moved == -1) {
        if (!(signals && fin)) {
          throw conflict(ctx, "answered an append without the offset it reached");
        }
        if (!Boolean.TRUE.equals(confirms)) {
          loop.reread(offsetRead(entity, ctx, def, dialect, ctrl), signals);
          if (!loop.complete) {
            throw conflict(ctx, "did not confirm the upload complete");
          }
          break;
        }
        moved = size;
      }
      long was = loop.offset;
      loop.settle(loop.stated(moved));
      if (Boolean.TRUE.equals(confirms)) {
        loop.judge(confirms, signals);
      }
      if (fin && loop.offset == size) {
        if (lastAnswerCompletes(signals, confirms)) {
          loop.complete = true;
        }
        else {
          loop.reread(offsetRead(entity, ctx, def, dialect, ctrl), signals);
          if (!loop.complete) {
            throw conflict(ctx, "did not confirm the upload complete");
          }
        }
      }
      else if (loop.offset <= was) {
        loop.failures++;
        attempt[0]++;
        if (attempts <= loop.failures) {
          throw conflict(ctx, "took no bytes of an append, more often than the attempts "
              + "option allows");
        }
        continue;
      }
      else {
        loop.failures = 0;
      }
      report.report(loop.offset, size, false);
    }

    report.report(loop.offset, size, true);
    return entity;
  }

  @FunctionalInterface
  private interface Reporter {
    void report(long offset, long size, boolean end);
  }

  // The state of one send(): the offset it holds, the furthest it sent, the
  // furthest the server acknowledged, and the failures and rewinds counted.
  private static final class Loop {
    final Context ctx;
    final State state;
    final Cursor cursor;
    final long size;
    final long attempts;
    long offset;
    long acked;
    long sent;
    long failures = 0;
    long rewinds = 0;
    boolean complete = false;

    Loop(Context ctx, State state, Cursor cursor, long size, long attempts, long offset) {
      this.ctx = ctx;
      this.state = state;
      this.cursor = cursor;
      this.size = size;
      this.attempts = attempts;
      this.offset = offset;
      this.acked = offset;
      this.sent = offset;
    }

    // An offset the server states: whole, within what was sent and the
    // size; one behind what it acknowledged is a rewind, which no later
    // success forgives.
    long stated(long told) {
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

    void settle(long at) {
      this.offset = at;
      this.state.offset = at;
      Prefix prefix = this.cursor.prefix;
      this.state.sha256 = prefix != null && prefix.settle(this.ctx, this.cursor, at)
          ? prefix.digest() : null;
      if (this.state.sha256 == null) {
        this.cursor.prefix = null;
      }
    }

    // The server's word completes an upload at its last byte, and refuses one before it.
    void judge(Boolean said, boolean signals) {
      boolean done = Boolean.TRUE.equals(said);
      if (done && this.offset < this.size) {
        throw conflict(this.ctx, "marked the upload complete before its last byte");
      }
      this.complete = this.offset == this.size && (!signals || done);
    }

    void reread(Read read, boolean signals) {
      settle(stated(read.offset()));
      judge(read.complete(), signals);
    }
  }

  // A source that can be read from its start must begin with the bytes the
  // session already holds, as far as a digest of them was kept.
  private static void verify(Context ctx, State state, Cursor cursor, long offset) {
    MessageDigest hash = sha256();
    if (hash == null) {
      return;
    }
    cursor.prefix = new Prefix(hash);
    if (state.sha256 != null && state.offset != null && cursor.replayable()) {
      if (!cursor.prefix.settle(ctx, cursor, state.offset)
          || !state.sha256.equals(cursor.prefix.digest())) {
        throw ctx.makeError("binary_resume_invalid", "The source is not the file the session "
            + "holds: its first " + state.offset + " bytes differ.");
      }
    }
    state.offset = offset;
    state.sha256 = cursor.prefix.settle(ctx, cursor, offset) ? cursor.prefix.digest() : null;
    if (state.sha256 == null) {
      cursor.prefix = null;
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

  private Map<String, Object> transfer(BinaryFeature.Dialect dialect, String phase,
      Map<String, String> headers) {
    Map<String, Object> transfer = this.feature.sessionTransfer();
    Map<String, Object> session = new LinkedHashMap<>();
    session.put("dialect", dialect.dialect());
    session.put("phase", phase);
    session.put("headers", headers);
    transfer.put("session", session);
    return transfer;
  }

  // The caller's control for one run of an operation, less its progress,
  // which only send() reports to.
  private static Map<String, Object> callCtrl(Map<String, Object> ctrl,
      Map<String, Object> transfer) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (ctrl != null) {
      out.putAll(ctrl);
    }
    out.remove("progress");
    out.put("transfer", transfer);
    return out;
  }

  private static Object run(SdkEntity entity, String op, Map<String, Object> arg,
      Map<String, Object> ctrl) {
    switch (op) {
      case "load": return entity.load(arg, ctrl);
      case "create": return entity.create(arg, ctrl);
      case "update": return entity.update(arg, ctrl);
      default: return entity.patch(arg, ctrl);
    }
  }

  private static Map<String, String> answerOf(Map<String, Object> transfer) {
    Object answer = asMap(transfer.get("session")).get("answer");
    return answer instanceof Map ? (Map<String, String>) answer : new LinkedHashMap<>();
  }

  private Read offsetRead(SdkEntity entity, Context ctx, Map<String, Object> def,
      BinaryFeature.Dialect dialect, Map<String, Object> ctrl) {
    Map<String, Object> transfer = transfer(dialect, "offset", dialect.offsetHeaders());
    try {
      run(entity, String.valueOf(def.get("offset")), new LinkedHashMap<>(),
          callCtrl(ctrl, transfer));
    }
    catch (SdkError err) {
      if (404 == err.status || 410 == err.status) {
        throw gone(ctx, err.status);
      }
      throw err;
    }
    Map<String, String> answer = answerOf(transfer);
    Map<String, Object> record = asMap(entity.data());
    long told = dialect.offsetOf(answer);
    long stated = dialect.sizeOf(answer);
    if (Transfer.UNFIT == told || Transfer.UNFIT == stated) {
      throw unfit(ctx);
    }
    long offset = 0 <= told ? told
        : whole(record.get("offset")) ? ((Number) record.get("offset")).longValue() : 0;
    Long size = 0 <= stated ? (Long) stated
        : whole(record.get("size")) ? (Long) ((Number) record.get("size")).longValue() : null;
    long limit = dialect.limitOf(answer);
    return new Read(offset, size, 0 < limit ? (Long) limit : null,
        dialect.signals() ? dialect.completeOf(answer) : null);
  }

  private static void append(SdkEntity entity, Map<String, Object> def,
      Map<String, Object> transfer, Cursor cursor, long offset, long length,
      Map<String, Object> ctrl) {
    transfer.put("total", length);
    Map<String, Object> data = new LinkedHashMap<>();
    data.put("$body", new Slice(cursor, offset, length));
    run(entity, String.valueOf(def.get("append")), data, callCtrl(ctrl, transfer));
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
  // slice in turn, and is spent the moment a slice it fed fails.
  static final class Cursor {
    final BinarySourceBase source;
    Prefix prefix;
    boolean failed = false;
    private InputStream reader;
    private long at = 0;

    Cursor(BinarySourceBase source) {
      this.source = source;
    }

    boolean replayable() {
      return this.source.replayable();
    }

    InputStream read(Context ctx, long start, long length) {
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
          if (n < 0) {
            throw ctx.makeError("binary_source_refused", "The source ended " + this.left
                + " bytes before the size the session was given.");
          }
          if (cursor.prefix != null) {
            cursor.prefix.feed(this.pos, buf, off, n);
          }
          this.pos += n;
          this.left -= n;
          if (!replay) {
            cursor.at += n;
          }
          return n;
        }

        @Override
        public void close() throws IOException {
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
      super("bytes", null, cursor.source.type);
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
