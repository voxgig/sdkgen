package JAVAPACKAGE.feature.binary.plugin.indirect;

import java.net.URI;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Base64;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.Future;
import java.util.function.BiConsumer;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Predicate;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.BinaryFar;
import JAVAPACKAGE.core.BinarySource;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Feature;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.feature.binary.BinarySession;
import JAVAPACKAGE.utility.Binary;
import JAVAPACKAGE.utility.BodyPlan;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.MakeFetchDef;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.PrepareHeaders;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;

import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.admit;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.answered;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.ask;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.endOf;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.failed;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.headerTexts;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.hookless;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.noted;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.parsed;

/** Files at links: those an operation hands out, and those a caller holds. */
@SuppressWarnings({"unchecked"})
public final class IndirectPlugin implements BinaryFeature.Indirect {

  public static final IndirectPlugin PLUGIN = new IndirectPlugin();

  // This near its end, a link that has been used, or that a record held, is
  // asked for again.
  private static final long MARGIN = 60000;

  // Another link would be answered the same: too large, a wrong range, too often.
  private static final List<Integer> STANDING = List.of(413, 416, 429);

  private static final List<Integer> GONE = List.of(401, 403, 410);

  // The methods that move a file, by its direction.
  private static final Map<String, List<String>> METHODS =
      Map.of("read", List.of("GET"), "write", List.of("PUT", "POST", "PATCH"));

  private static final String FORM_FILE = "file";

  // A URL, or a path from the root of its server: any other text is relative to
  // the path of the answer that it stands in.
  private static final Pattern ROOTED =
      Pattern.compile("^\\s*(?:[a-z][a-z0-9+.-]*:)?[/\\\\].*", Pattern.CASE_INSENSITIVE | Pattern.DOTALL);

  private static final String OCTET_MEDIA = "application/octet-stream";

  private static final Map<Integer, String> HEX = Map.of(64, "sha-256", 128, "sha-512");
  private static final Map<Integer, String> BASE64 = Map.of(43, "sha-256", 86, "sha-512");
  private static final Pattern HEX_TEXT = Pattern.compile("[0-9A-Fa-f]+");
  private static final Pattern BASE64_TEXT = Pattern.compile("[A-Za-z0-9+/]+");
  private static final Pattern DIGEST_FIELD =
      Pattern.compile("sha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):", Pattern.CASE_INSENSITIVE);

  private static final SecureRandom RANDOM = new SecureRandom();

  private IndirectPlugin() {}

  @Override
  public String name() {
    return "indirect";
  }

  @Override
  public BinaryFar source(Context ctx, Object url, Map<String, Object> opts) {
    return new BinaryLink(ctx, url, opts == null ? Map.of() : opts);
  }

  @Override
  public void read(BinaryFeature feature, BinaryDelegate.Call call, Map<String, Object> opts,
      Map<String, Object> ctrl, Map<String, Object> transfer) {
    new LinkCall(feature, call, transfer, false).run(opts, ctrl);
  }

  @Override
  public void write(BinaryFeature feature, BinaryDelegate.Call call, Object source,
      Map<String, Object> opts, Map<String, Object> ctrl, Map<String, Object> transfer) {
    new LinkCall(feature, call, transfer, false).write(source, opts, ctrl);
  }

  @Override
  public void show(BinaryFeature feature, BinaryDelegate.Call call, Map<String, Object> opts,
      Map<String, Object> ctrl, Map<String, Object> transfer) {
    new LinkCall(feature, call, transfer, true).run(opts, ctrl);
  }

  @Override
  public void abort(Context ctx, Object token, Map<String, Object> ctrl) {
    LinkSession.abandon(ctx, token, ctrl);
  }

  static List<Object> list(Object value) {
    return value instanceof List ? (List<Object>) value : List.of();
  }

  private static Map<String, Object> map(Object value) {
    return value instanceof Map ? (Map<String, Object>) value : Map.of();
  }

  // The first of these that is some text.
  private static String text(Object... given) {
    return Stream.of(given).filter(Objects::nonNull).map(Plain::wireText)
        .filter((text) -> !text.isEmpty()).findFirst().orElse("");
  }

  // Null where the link states no field, and names none for the file.
  private static LinkRequest.Form formOf(Object stated, Object named) {
    String file = named == null || "".equals(named) ? FORM_FILE : String.valueOf(named);
    Map<String, Object> fields = new LinkedHashMap<>();
    map(Plain.nameMap(stated)).forEach((name, value) -> {
      if (value != null && !file.equals(name)) {
        fields.put(name, value);
      }
    });
    return named == null && fields.isEmpty() ? null : new LinkRequest.Form(fields, file);
  }

  // A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
  // Anything else counts as none.
  private static String[] digestOf(Object stated) {
    String text = stated instanceof String ? ((String) stated).trim() : "";
    Matcher field = DIGEST_FIELD.matcher(text);
    boolean named = field.matches();
    String hexed = HEX.get(text.length());
    if (!named && hexed != null && HEX_TEXT.matcher(text).matches()) {
      return new String[] {hexed,
          Base64.getEncoder().encodeToString(HexFormat.of().parseHex(text))};
    }
    String bare = (named ? field.group(1) : text).replaceFirst("={1,2}$", "");
    String algorithm = BASE64_TEXT.matcher(bare).matches() ? BASE64.get(bare.length()) : null;
    if (algorithm == null
        || (named && !text.toLowerCase(Locale.ROOT).startsWith(algorithm))) {
      return null;
    }
    return new String[] {algorithm, bare + "=".repeat((4 - bare.length() % 4) % 4)};
  }

  static URI urlOf(Context ctx, Object given, URI base) {
    try {
      return Fetcher.resolveLocation(base, String.valueOf(given));
    }
    catch (IllegalArgumentException err) {
      throw ctx.makeError("binary_link_refused",
          "The file transfer does not use its link: it is not a URL.");
    }
  }

  // What is known of a file at a link that the caller gave.
  static Map<String, Object> farFact(String dir, Object media, Object session) {
    Map<String, Object> fact = new LinkedHashMap<>();
    fact.put("url", "");
    fact.put("slot", "");
    fact.put("dir", dir);
    if (media != null) {
      fact.put("media", media);
    }
    if (session != null) {
      fact.put("session", session);
    }
    return fact;
  }

  // Whether a link the entity's record held can still be used: it states no end,
  // or a time that is not near. A lifetime counts from an answer long past, and an
  // end in a header went with that answer.
  private static boolean fresh(LinkRequest.Link link, Object record) {
    Object expires = link.fact.get("expires");
    return link.ends != null ? !link.ends.lasting() && !due(link)
        : !String.valueOf(expires).startsWith(BinarySession.HEADER)
            && BinarySession.valueAt(expires, record, null) == null;
  }

  private static boolean due(LinkRequest.Link link) {
    return link.ends != null && link.ends.before(MARGIN);
  }

  private static Map<String, Object> shown(LinkRequest.Link link) {
    Object session = link.fact.get("session");
    Map<String, Object> info = new LinkedHashMap<>();
    info.put("url", link.url.toString());
    info.put(session == null ? "method" : "session", session == null ? link.method : session);
    info.put("headers", new LinkedHashMap<>(link.headers));
    if (link.form != null) {
      info.put("fields", new LinkedHashMap<>(link.form.fields()));
      info.put("file", link.form.file());
    }
    if (link.ends != null) {
      info.put("expires", link.ends.text());
    }
    if ("write".equals(link.fact.get("dir")) && link.fact.get("complete") != null) {
      info.put("complete", endArgs(link));
    }
    return info;
  }

  // What the operation that ends a write takes beside the arguments of the match.
  private static Map<String, Object> endArgs(LinkRequest.Link link) {
    Object action = Struct.getprop(link.fact.get("complete"), "action", null);
    Map<String, Object> args = new LinkedHashMap<>();
    if (action != null) {
      args.put("$action", action);
    }
    args.putAll(link.completes);
    return args;
  }

  // A server that honours the first request's key would answer it again, with
  // the link that has just been refused.
  private static void rekey(Context ctx) {
    String name = BinarySession.keyHeader(ctx);
    String sent = ctx.spec.headers.keySet().stream().filter(name::equalsIgnoreCase).findFirst()
        .orElse(null);
    if (sent == null) {
      return;
    }
    ctx.spec.headers = new LinkedHashMap<>(ctx.spec.headers);
    PrepareHeaders.dropHeaders(ctx.spec.headers, List.of(name));
    for (Feature feature : ctx.client.features) {
      if ("idempotency".equals(feature.getName())) {
        feature.preRequest(ctx);
      }
    }
    if (Response.headerValue(ctx.spec.headers, name).isEmpty()) {
      byte[] key = new byte[12];
      RANDOM.nextBytes(key);
      ctx.spec.headers.put(sent, HexFormat.of().formatHex(key));
    }
  }

  // The form that a link takes its file in, by the encoder that the SDK's own
  // multipart bodies have.
  private static Map<String, Object> encodeForm(Context ctx, LinkRequest.Form form,
      BinarySourceBase source, String media) {
    Object encode = ctx.utility.codec == null ? null : ctx.utility.codec.get("multipart");
    if (!(encode instanceof Utility.EncodeFn)) {
      throw ctx.makeError("body_codec_missing",
          "This SDK was generated without a multipart encoder.");
    }
    List<Object> fields = new ArrayList<>();
    form.fields().keySet().forEach((name) -> fields.add(Map.of("name", name)));
    Map<String, Object> file = new LinkedHashMap<>();
    file.put("name", form.file());
    file.put("binary", true);
    file.put("media", media);
    fields.add(file);
    Context formed = ctx.clone();
    formed.point = Map.of("body", Map.of("kind", "multipart", "fields", fields));
    return ((Utility.EncodeFn) encode).encode(formed, form.fields(), Map.of(form.file(), source));
  }

  /**
   * One call by a link: the operation that hands the link out, and within its
   * run the leg, the request at the link's URL, or the requests of the upload
   * session that it opens.
   */
  private static final class LinkCall {
    private final BinaryFeature feature;
    private final BinaryDelegate.Call call;
    private final Map<String, Object> transfer;
    private final boolean peek;
    private LinkRequest.Link link;
    // Whether the link is one the entity's record held before the call.
    private boolean held = false;
    private int links = 0;
    private int legs = 0;
    // The operation's run, whose control holds a failure that is not thrown.
    private Context ran;
    private BinarySourceBase source;
    // What a write was given for an upload session: its options, and the token of
    // one that it takes up again.
    private Map<String, Object> opts;
    private Map<String, Object> token;

    LinkCall(BinaryFeature feature, BinaryDelegate.Call call, Map<String, Object> transfer,
        boolean peek) {
      this.feature = feature;
      this.call = call;
      this.transfer = transfer;
      this.peek = peek;
    }

    void run(Map<String, Object> opts, Map<String, Object> ctrl) {
      if (this.call.far() != null) {
        alone(ctrl);
      }
      else {
        operate(opts, ctrl);
      }
    }

    void write(Object given, Map<String, Object> opts, Map<String, Object> ctrl) {
      this.opts = opts == null ? Map.of() : opts;
      Object signal = ctrl == null ? null : ctrl.get("signal");
      this.source = sourceOf(given, signal instanceof Future ? (Future<?>) signal : null);
      this.transfer.put("total", this.source == null || this.source.size() < 0 ? null
          : (Object) this.source.size());
      try {
        sessions();
        run(opts, ctrl);
      }
      finally {
        // A stream that no request came to read is let go all the same.
        if (this.source != null) {
          this.source.release();
        }
      }
    }

    // What a write was handed, checked before a link to it is asked for. Null
    // where the call is given up on as its stream is read: its run then says so.
    private BinarySourceBase sourceOf(Object given, Future<?> signal) {
      Context ctx = this.call.entctx();
      if (this.opts.get("digest") != null) {
        throw ctx.makeError("binary_link_refused", "The digest option sends a header, and a file "
            + "sent to a link goes with none but those that the link states.");
      }
      Object read = given;
      try {
        read = Binary.isStream(given) ? Media.rawBody(ctx, given, signal) : given;
      }
      catch (RuntimeException err) {
        if (signal != null && signal.isDone()) {
          return null;
        }
        throw err;
      }
      BinarySourceBase source = Binary.asSource(read);
      if (source == null) {
        throw ctx.makeError("binary_source_refused", "put() takes bytes, a String, a stream or a "
            + "source built by client.binary.");
      }
      if (source.spent()) {
        throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one "
            + "has been: build a new one to send it again.");
      }
      return source;
    }

    // What the upload sessions that this call may open ask of it, checked before
    // any request: a file that none of its links takes is refused at once.
    private void sessions() {
      if (this.opts.get("resume") != null) {
        List<Object> dialects = stated().stream().map((fact) -> fact.get("session"))
            .filter(Objects::nonNull).toList();
        this.token = LinkSession.resumed(this.call.entctx(), this.opts.get("resume"), this.call,
            dialects);
      }
      RuntimeException refusal = null;
      for (Map<String, Object> fact : stated()) {
        try {
          if (fact.get("session") != null) {
            dialect(fact);
          }
          return;
        }
        catch (RuntimeException err) {
          refusal = refusal == null ? err : refusal;
        }
      }
      if (refusal != null) {
        throw refusal;
      }
    }

    // The links of every point that this call may go to.
    private List<Map<String, Object>> stated() {
      if (this.call.far() != null) {
        return facts(Map.of("links", List.of(((BinaryLink) this.call.far()).fact("write"))));
      }
      Object points = Struct.getpath(this.call.entctx().config,
          List.of("entity", this.call.name(), "op", this.call.op(), "points"));
      String action = text(this.call.select().get("$action"));
      return list(points).stream()
          .filter((point) -> action.equals(text(Struct.getprop(Struct.getprop(point, "select"),
              "$action", null))))
          .flatMap((point) -> facts(point).stream()).toList();
    }

    private BinaryFeature.LinkDialect dialect(Map<String, Object> fact) {
      return LinkSession.dialect(this.feature, this.call, fact, this.source, size());
    }

    private Long size() {
      return Stream.of(this.opts.get("size"), this.transfer.get("total"),
          this.token == null ? null : this.token.get("size")).filter(BinarySession::whole)
          .map((n) -> ((Number) n).longValue()).findFirst().orElse(null);
    }

    // The run of the link's own operation, which the leg is a part of.
    private void operate(Map<String, Object> opts, Map<String, Object> ctrl) {
      Object args = opts == null ? null : opts.get("args");
      if (args != null && !(args instanceof Map)) {
        throw this.call.entctx().makeError("request_args_invalid", "The args option is a Map: the "
            + "fields that the operation which answers the link takes.");
      }
      Map<String, Object> transfer = this.transfer;
      transfer.put("via", "link");
      transfer.put("filed", this.call.filed());
      transfer.put("held", this.token != null || !asks());
      transfer.put("linking", (Predicate<Map<String, Object>>) (point) -> !facts(point).isEmpty());
      transfer.put("before", (Consumer<Context>) this::before);
      transfer.put("answered", (Consumer<Context>) this::answered);
      transfer.put("again", again());
      Map<String, Object> passed = new LinkedHashMap<>(map(ctrl));
      passed.put("transfer", transfer);
      Map<String, Object> arg = new LinkedHashMap<>(map(args));
      arg.putAll(this.call.select());
      this.call.run(arg, passed);
      if (writes() && !this.peek && this.ran != null && this.ran.ctrl.err == null
          && complete(ctrl)) {
        ended();
      }
    }

    private BiFunction<Context, Map<String, Object>, Response> again() {
      return (ctx, headers) -> fetch(ctx, asking(headers));
    }

    // A session that has done all it was opened for leaves no token.
    private void ended() {
      if (this.link != null && this.link.fact.get("session") != null) {
        this.feature.dropSession(this.link.url.toString());
      }
    }

    // The operation that tells the API its bytes have arrived, as any other call
    // of it: false where that fails without a throw. The entity takes the answer
    // only where that is its own record.
    private boolean complete(Map<String, Object> ctrl) {
      Object complete = this.link == null ? null : this.link.fact.get("complete");
      if (complete == null) {
        return true;
      }
      SdkEntity entity = this.call.entity();
      Context ctx = this.call.entctx();
      SdkEntity told = BinarySession.copyOf(entity);
      Map<String, Object> passed = BinarySession.innerCtrl(ctx, ctrl);
      boolean throwing = !Boolean.FALSE.equals(passed.put("throw", true));
      try {
        BinaryDelegate.run(told, String.valueOf(Struct.getprop(complete, "op")), endArgs(this.link),
            passed);
      }
      catch (RuntimeException err) {
        if (throwing) {
          throw err;
        }
        return false;
      }

      Object field = Struct.getpath(ctx.config, List.of("entity", entity.getName(), "id", "field"));
      Function<Object, String> id = (held) -> text(Struct.getprop(held, field, null));
      String own = text(id.apply(entity.heldData()), id.apply(entity.heldMatch()));
      if (!own.isEmpty() && own.equals(id.apply(told.heldData()))) {
        entity.hold(told.heldData(), told.heldMatch());
      }
      return true;
    }

    // A link the caller gave: no operation, so no hooks, and held by the
    // client's allow options as direct() is.
    private void alone(Map<String, Object> ctrl) {
      BinaryLink far = (BinaryLink) this.call.far();
      Context root = far.ctx.client.getRootCtx();
      LinkRequest.directAllowed(root);
      this.transfer.put("owner", far);
      this.transfer.put("again", again());
      hookless(root, ctrl, this.transfer, (ctx) -> {
        if (this.transfer.get("ifMatch") != null || this.transfer.get("ifNoneMatch") != null) {
          throw ctx.makeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request "
              + "for a link, and none is asked for here.");
        }
        take(far.link(ctx, this.call.direction(), this.token != null));
        move(ctx);
        ended();
      });
    }

    private boolean writes() {
      return "write".equals(this.call.direction());
    }

    private boolean plain() {
      return this.call.select().get("$action") == null;
    }

    // Whether asking again changes nothing at the API: an action hands out
    // links, and a plain load reads. A part's operation is asked for each part.
    private boolean asks() {
      return this.call.parts() || !plain() || "load".equals(this.call.op());
    }

    // Another link and its leg stay within the attempts a transfer has.
    private boolean renewable() {
      return asks() && Math.max(this.links, this.legs) < BinarySession.option(
          this.feature.options().get("attempts"), BinarySession.ATTEMPTS);
    }

    // The URL of the operation's own request, which a link in its answer may be
    // relative to.
    private String askedAt(Context ctx) {
      Result result = ctx.result;
      ctx.result = new Result(new LinkedHashMap<>());
      try {
        return ctx.utility.makeUrl.apply(ctx);
      }
      catch (RuntimeException err) {
        throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: it is "
            + "relative to the URL of an answer, and the entity does not hold what that URL is "
            + "made of.");
      }
      finally {
        ctx.result = result;
      }
    }

    // Before the operation's request: the entity's record may hold the link, and
    // a token does. Then nothing is asked, and the answer the steps after it read
    // is empty.
    private void before(Context ctx) {
      this.ran = ctx;
      if ((this.token == null && (this.call.parts() || !plain()))
          || ctx.out.get("request") != null) {
        return;
      }
      boolean asks = this.token == null && asks();
      if (this.transfer.get("ifMatch") != null || this.transfer.get("ifNoneMatch") != null) {
        if (!asks) {
          throw ctx.makeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request "
              + "for a link, and this link is one the entity holds already.");
        }
        return;
      }
      Object record = ctx.entity.heldData();
      Function<String, LinkRequest.Link> read = (from) -> this.token == null
          ? read(ctx, record, null, from)
          : LinkSession.tokenLink(this.token, facts(ctx.point).get(0), parsed(from));
      LinkRequest.Link link = read.apply(ctx.spec.base);
      // Which answer a record came from is not known: a list's has another URL.
      if (asks && (link == null || link.relative || !fresh(link, record))) {
        return;
      }
      if (link == null) {
        throw missing(ctx);
      }
      take(link.relative ? read.apply(askedAt(ctx)) : link);
      this.held = true;
      ctx.result = new Result(new LinkedHashMap<>());
      ctx.response = new Response(new LinkedHashMap<>(Map.of("status", 200)));
      ctx.out.put("request", ctx.response);
    }

    private void answered(Context ctx) {
      boolean kept = false;
      try {
        if (!this.held) {
          take(given(ctx));
        }
        if (this.peek) {
          this.transfer.put("stated", shown(this.link));
          return;
        }
        move(ctx);
        // The answer to a plain load is the entity's record, and that to a
        // part's operation the part's.
        kept = !this.held && (this.call.parts() || (plain() && "load".equals(ctx.op.name)));
      }
      finally {
        if (!kept) {
          Result result = ctx.result;
          result.body = null;
          result.text = null;
          result.resdata = null;
          result.resmatch = null;
          ctx.out.put("result", result);
        }
      }
    }

    private void move(Context ctx) {
      try {
        if (this.link.fact.get("session") != null) {
          session(ctx);
          return;
        }
        Response response = fetch(ctx, asking(Map.of()));
        if (writes()) {
          Fetcher.release(response);
          this.feature.stored(this.transfer, response.status, response.headers);
          return;
        }
        // The reader counts the body it reads as an attempt.
        this.transfer.put("attempt", this.legs - 1);
        ((BiConsumer<Context, Response>) this.transfer.get("receive")).accept(ctx, response);
      }
      finally {
        this.transfer.put("leg", false);
      }
    }

    // The file goes to an upload session in appends. All of them are this one
    // transfer, and one that fails for good leaves the slot its token.
    private void session(Context ctx) {
      BinarySession.State state = new BinarySession.State();
      if (this.token != null) {
        state.size = LinkSession.number(this.token, "size");
        state.offset = LinkSession.number(this.token, "offset");
        state.sha256 = (String) this.token.get("sha256");
        state.resumed = true;
      }
      LinkSession.LinkWay way = new LinkSession.LinkWay(this.feature, ctx, this.call, this.link,
          dialect(this.link.fact), size(), this.token);
      this.transfer.put("link", this.link.fact);
      this.transfer.put("leg", true);
      Map<String, Object> ctrl = new LinkedHashMap<>();
      ctrl.put("signal", ctx.ctrl.signal);
      try {
        this.feature.sessions().drive(way, state, this.source, this.transfer, this.opts, ctrl);
      }
      catch (RuntimeException err) {
        SdkError known = err instanceof SdkError ? (SdkError) err : null;
        ctx.result.status = known == null ? -1 : known.status;
        if (state.refused != null
            || (known != null && "binary_session_expired".equals(known.code))) {
          ended();
        }
        throw err;
      }
      this.feature.stored(this.transfer, way.last == null ? null : way.last.status,
          way.last == null ? null : way.last.headers);
      if (way.answer != null) {
        ((Map<String, Object>) this.transfer.get("info")).put("answer", way.answer);
      }
    }

    // What a read's leg asks of the file, a resume's own part and validator over
    // the call's.
    private Map<String, Object> asking(Map<String, Object> over) {
      Map<String, Object> headers = new LinkedHashMap<>();
      if (!writes()) {
        headers.putAll(this.feature.fileHeaders(this.transfer));
        headers.putAll(over);
      }
      return headers;
    }

    // The link in the answer the operation has just had.
    private LinkRequest.Link given(Context ctx) {
      Result result = ctx.result;
      if (300 <= result.status) {
        throw ctx.makeError("request_status",
            "request: " + result.status + ": " + result.statusText);
      }
      result.ok = true;
      ctx.utility.transformResponse.apply(ctx);
      result.ok = false;
      Object record = result.resdata instanceof List
          ? list(result.resdata).stream().findFirst().orElse(null) : result.resdata;
      LinkRequest.Link link = read(ctx, record, result.headers,
          text(ctx.out.get("answerUrl"), ctx.spec.url));
      if (link == null) {
        throw missing(ctx);
      }
      return link;
    }

    // The links a point states for this slot, in this direction: to the file,
    // then to an upload session that the SDK knows. A token goes by one of its own
    // kind alone.
    private List<Map<String, Object>> facts(Object point) {
      List<Map<String, Object>> files = new ArrayList<>();
      List<Map<String, Object>> sessions = new ArrayList<>();
      for (Object given : list(Struct.getprop(point, "links"))) {
        Map<String, Object> fact = map(given);
        Object session = fact.get("session");
        if (!this.call.slot().equals(fact.get("slot"))
            || !this.call.direction().equals(fact.get("dir"))) {
          continue;
        }
        if (session == null) {
          files.add(fact);
        }
        else if (writes() && BinarySession.plugin(session) != null
            && (this.token == null || session.equals(this.token.get("dialect")))) {
          sessions.add(fact);
        }
      }
      if (this.token == null) {
        sessions.addAll(0, files);
      }
      return sessions;
    }

    // The first of them that the record holds.
    private LinkRequest.Link read(Context ctx, Object record, Object headers, String from) {
      Function<Object, Object> stated = (path) -> BinarySession.valueAt(path, record, headers);
      Function<Object, Map<String, Object>> each = (paths) -> {
        Map<String, Object> values = new LinkedHashMap<>();
        map(paths).forEach((name, path) -> {
          if (stated.apply(path) != null) {
            values.put(name, stated.apply(path));
          }
        });
        return values;
      };
      for (Map<String, Object> fact : facts(ctx.point)) {
        Object url = stated.apply(fact.get("url"));
        if (url == null || "".equals(url)) {
          continue;
        }
        Map<String, Object> send = map(fact.get("send"));
        LinkRequest.Link link = new LinkRequest.Link();
        link.from = parsed(from);
        link.url = urlOf(ctx, url, link.from);
        link.relative = !ROOTED.matcher(String.valueOf(url)).matches();
        link.fact = fact;
        link.form = writes() && fact.get("session") == null
            ? formOf(stated.apply(fact.get("fields")), send.get("file")) : null;
        link.method = text(stated.apply(fact.get("method")), send.get("method"),
            !writes() ? "GET" : link.form == null ? "PUT" : "POST").toUpperCase(Locale.ROOT);
        link.headers = headerTexts(send.get("headers"));
        link.headers.putAll(headerTexts(fact.get("headers") instanceof String
            ? stated.apply(fact.get("headers")) : each.apply(fact.get("headers"))));
        link.completes = each.apply(Struct.getprop(fact.get("complete"), "fields", null));
        link.digest = digestOf(stated.apply(fact.get("digest")));
        link.ends = endOf(stated.apply(fact.get("expires")));
        return link;
      }
      return null;
    }

    private SdkError missing(Context ctx) {
      Object action = this.call.select().get("$action");
      List<String> places = facts(ctx.point).stream().map((fact) -> text(fact.get("url"))).toList();
      return ctx.makeError("binary_link_missing", "The binary slot \"" + this.call.slot()
          + "\" of entity \"" + this.call.name() + "\" is " + (writes() ? "written" : "read")
          + " by a link, and " + (asks() ? "the answer to " : "the record that the entity has from ")
          + this.call.op() + (action == null ? "" : " (" + action + ")") + " holds none at "
          + text(String.join(" or ", places), "the place the model names") + ".");
    }

    private void take(LinkRequest.Link link) {
      this.links++;
      this.link = link;
      this.transfer.put("media", text(link.fact.get("media"), "*/*"));
      this.transfer.put("digest", link.digest);
    }

    // Asks the link's operation again, for a link under a key of its own.
    private void renew(Context ctx) {
      Utility utility = ctx.utility;
      Result result = ctx.result;
      this.transfer.put("leg", false);
      this.transfer.remove("link");
      rekey(ctx);
      ctx.out.remove("request");
      Response response = utility.makeRequest.apply(ctx);
      ctx.out.put("request", response);
      // The step that waits on this one holds the call's result.
      result.take(ctx.result);
      ctx.result = result;
      utility.resultBasic.apply(ctx);
      utility.resultHeaders.apply(ctx);
      utility.resultBody.apply(ctx);
      utility.graphqlErrors.apply(ctx);
      if (result.err != null) {
        throw result.err;
      }
      this.held = false;
      take(given(ctx));
    }

    // The answer that carries the file, or takes it, by a new link where one used
    // before is about to end or the far end refuses the one in hand: once each.
    private Response fetch(Context ctx, Map<String, Object> headers) {
      if (this.link.used && due(this.link) && renewable()) {
        renew(ctx);
      }
      for (boolean renewed = false;; renewed = true) {
        Response response = leg(ctx, headers);
        int status = response.status;
        if (200 == status || 206 == status || (writes() && 200 <= status && status < 300)) {
          return response;
        }
        if (!renewed && 400 <= status && status < 500 && !STANDING.contains(status)
            && renewable() && (!writes() || this.source.replayable())) {
          Fetcher.release(response);
          renew(ctx);
          continue;
        }
        throw GONE.contains(status)
            ? failed(ctx, response, "The link to the file is no longer accepted",
                "binary_link_expired")
            : failed(ctx, response, "The file could not be " + (writes() ? "written" : "read")
                + " by its link", "binary_link_failed");
      }
    }

    private Response leg(Context ctx, Map<String, Object> headers) {
      LinkRequest.Link link = this.link;
      List<String> moving = METHODS.get(this.call.direction());
      admit(ctx, link, link.method, moving.contains(link.method) ? null : "it is for a "
          + link.method + ", and a file is " + (writes() ? "written" : "read") + " with "
          + String.join(" or ", moving));

      link.used = true;
      this.legs++;
      this.transfer.put("link", link.fact);
      this.transfer.put("leg", true);
      ctx.result.status = -1;

      Map<String, Object> all = new LinkedHashMap<>(link.headers);
      all.putAll(headers);
      Map<String, Object> sent = new LinkedHashMap<>();
      sent.put("method", link.method);
      sent.put("signal", ctx.ctrl.signal);
      sent.put("transfer", record(link));
      sent.put("headers", all);
      BodyPlan plan = null;
      Response response;
      try {
        if (writes()) {
          plan = load(ctx, link, sent);
        }
        else {
          this.transfer.put("attempt", this.legs);
        }
        response = LinkRequest.answered(ctx, this.feature.ready(ctx, this.transfer, link.method,
            () -> ask(ctx, link, sent)));
      }
      catch (RuntimeException err) {
        // A source that failed as it was read says why; the transport names itself.
        throw plan != null && plan.failure != null && !ctx.ctrl.cancelled() ? plan.failure : err;
      }
      finally {
        if (plan != null) {
          plan.release();
        }
      }
      if (writes() && plan == null) {
        this.transfer.put("count", this.transfer.get("total"));
      }
      noted(ctx, link, response);
      return response;
    }

    // A request's own: what a late answer to it reads is not what the call has
    // come to by then.
    private Map<String, Object> record(LinkRequest.Link link) {
      Map<String, Object> record = new LinkedHashMap<>();
      record.put("slot", this.call.slot());
      record.put("direction", this.call.direction());
      record.put("via", "link");
      record.put("filed", this.call.filed());
      record.put("leg", true);
      record.put("link", link.fact);
      return record;
    }

    // Puts the file into a write's request, as it is or in the link's form.
    // A source read as it is sent goes by a plan, any other from memory.
    private BodyPlan load(Context ctx, LinkRequest.Link link, Map<String, Object> sent) {
      Map<String, Object> headers = (Map<String, Object>) sent.get("headers");
      String media = media(ctx, link.fact);
      Object body;
      if (link.form == null) {
        String type = text(headers.get("content-type"), this.source.type, media, OCTET_MEDIA);
        headers.put("content-type", type);
        body = this.source instanceof BinarySource ? ((BinarySource) this.source).data
            : new BodyPlan(new ArrayList<>(List.of(this.source)), type);
      }
      else {
        Map<String, Object> encoded = encodeForm(ctx, link.form, this.source, media);
        headers.put("content-type", encoded.get("type"));
        body = encoded.get("body");
      }
      headers.remove("content-length");
      if (body instanceof BodyPlan) {
        MakeFetchDef.planBody(ctx, (BodyPlan) body, sent, this.transfer);
        return (BodyPlan) body;
      }
      this.transfer.put("attempt", ((Number) this.transfer.get("attempt")).intValue() + 1);
      this.transfer.put("count", 0L);
      sent.put("body", body);
      return null;
    }

    // The type the model declares for the slot, where it is one and no pattern:
    // that of the operation that writes it directly, else the link's.
    private String media(Context ctx, Map<String, Object> fact) {
      String filed = this.call.filed().op();
      Object points = filed == null ? null : Struct.getpath(ctx.config,
          List.of("entity", this.call.name(), "op", filed, "points"));
      Object direct = list(points).stream()
          .filter((point) -> "raw".equals(Struct.getprop(Struct.getprop(point, "body"), "kind"))
              && this.call.slot().equals(text(Struct.getprop(Struct.getprop(point, "select"),
                  "$action", null))))
          .findFirst().orElse(null);
      return Stream.of(Struct.getprop(Struct.getprop(direct, "body"), "media", ""),
          fact.getOrDefault("media", "")).filter(String.class::isInstance).map(String.class::cast)
          .filter((type) -> !type.isEmpty() && !type.contains("*")).findFirst().orElse(null);
    }
  }

  /**
   * A file at a URL the caller holds, with a slot handle's methods. There is no
   * operation to ask for another link, so its first refusal fails.
   */
  static final class BinaryLink implements BinaryDelegate.Far {
    final Context ctx;
    private final URI url;
    private final Map<String, Object> opts;
    // A number of seconds counts from here, not from each call.
    private final LinkRequest.End ends;

    BinaryLink(Context ctx, Object url, Map<String, Object> opts) {
      this.ctx = ctx.utility.makeContext.apply(
          new LinkedHashMap<>(Map.of("opname", "direct")), ctx);
      this.url = urlOf(this.ctx, url, base(this.ctx));
      this.opts = new LinkedHashMap<>(opts);
      Object session = this.opts.get("session");
      if (session != null && BinarySession.plugin(session) == null) {
        throw this.ctx.makeError("binary_link_refused", "The session option of "
            + "client.binary.link() names no upload session that this SDK knows.");
      }
      LinkRequest.End end = endOf(this.opts.get("expires"));
      this.ends = end == null ? null : new LinkRequest.End(end.at(), false);
      Transfer.registerCapability(this.ctx, this.url);
    }

    private static URI base(Context ctx) {
      return parsed(Option.option(ctx, Option.OPTION.get("base")));
    }

    @Override
    public byte[] bytes(Map<String, Object> opts, Map<String, Object> ctrl) {
      return feature().bytes(call("read"), opts, ctrl);
    }

    @Override
    public BinaryFar put(Object source, Map<String, Object> opts, Map<String, Object> ctrl) {
      feature().put(call("write"), source, opts, ctrl);
      return this;
    }

    @Override
    public java.io.InputStream stream(Map<String, Object> opts, Map<String, Object> ctrl) {
      return feature().stream(call("read"), opts, ctrl);
    }

    @Override
    public BinaryFar pipe(Object sink, Map<String, Object> opts, Map<String, Object> ctrl) {
      feature().pipe(call("read"), sink, opts, ctrl);
      return this;
    }

    @Override
    public BinaryFar save(Object path, Map<String, Object> opts, Map<String, Object> ctrl) {
      feature().save(call("read"), path, opts, ctrl);
      return this;
    }

    @Override
    public BinaryFar saveInto(Object dir, Map<String, Object> opts, Map<String, Object> ctrl) {
      feature().saveInto(call("read"), dir, opts, ctrl);
      return this;
    }

    @Override
    public Map<String, Object> info() {
      return feature().info(this, "");
    }

    @Override
    public Map<String, Object> token() {
      return feature().token(this, "");
    }

    @Override
    public String url() {
      return this.url.toString();
    }

    Map<String, Object> fact(String dir) {
      return farFact(dir, this.opts.get("type"), this.opts.get("session"));
    }

    // The link as a call uses it, one past the end its caller stated refused: an
    // upload that is taken up again goes by the end in its token. The method
    // given is that of a write.
    LinkRequest.Link link(Context ctx, String dir, boolean resumes) {
      Object session = this.opts.get("session");
      if (session != null && "read".equals(dir)) {
        throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: it "
            + "opens an upload session, which is written and never read.");
      }
      if (!resumes && this.ends != null && this.ends.at() <= System.currentTimeMillis()) {
        throw ctx.makeError("binary_link_expired", "The link to the file ended at "
            + this.ends.text() + ".");
      }
      LinkRequest.Link link = new LinkRequest.Link();
      link.url = this.url;
      link.from = base(ctx);
      link.fact = fact(dir);
      link.method = "read".equals(dir) ? "GET"
          : text(this.opts.get("method"), "PUT").toUpperCase(Locale.ROOT);
      link.headers = headerTexts(this.opts.get("headers"));
      link.digest = digestOf(this.opts.get("digest"));
      link.ends = session == null ? null : this.ends;
      return link;
    }

    // Never the URL, which is a secret.
    @Override
    public String toString() {
      return Map.of("binary$", "link").toString();
    }

    private BinaryDelegate feature() {
      return this.ctx.client.binaryFeature();
    }

    private BinaryDelegate.Call call(String direction) {
      return new BinaryDelegate.Call(null, this, this.ctx, "", "direct", Map.of(), direction,
          new JAVAPACKAGE.utility.OpKey.Filed(null, null), false);
    }
  }
}
