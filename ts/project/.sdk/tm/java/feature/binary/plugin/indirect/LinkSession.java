package JAVAPACKAGE.feature.binary.plugin.indirect;

import java.net.URI;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.feature.binary.BinarySession;
import JAVAPACKAGE.utility.BodyPlan;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Json;
import JAVAPACKAGE.utility.MakeFetchDef;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.OpKey;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.ResultBody;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;

import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.admit;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.answered;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.ask;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.endOf;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.failed;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.noted;
import static JAVAPACKAGE.feature.binary.plugin.indirect.LinkRequest.parsed;

/**
 * An upload session at a link's URL. A token is the record of one that a slot
 * can take up again: its URL is a capability, so the whole of it is a secret.
 */
@SuppressWarnings({"unchecked"})
final class LinkSession {

  private static final String OCTET_MEDIA = "application/octet-stream";

  // The most that is read of the JSON in a far end's answer.
  private static final int ANSWER_MAX = 65536;

  // What a session that is no more answers a request to end it. A 499 is the
  // answer of one that has just been cancelled.
  private static final List<Integer> ENDED = List.of(404, 410, 499);

  private LinkSession() {}

  private static SdkError invalid(Context ctx, String why) {
    return ctx.makeError("binary_resume_invalid", "The resume token does not fit this upload: "
        + why + ".");
  }

  // How the upload session that an entity is ends, by the operation that its API
  // has for it.
  private static String ending(Context ctx, Object token) {
    Object entity = Struct.getprop(Struct.getprop(ctx.config, "entity", null),
        Struct.getprop(token, "entity", ""), null);
    Object session = Struct.getprop(entity, "session", null);
    if (!BinarySession.PARTS.equals(Struct.getprop(session, "dialect", null))) {
      return "call its remove() to end it";
    }
    Object abort = Struct.getprop(session, "abort", null);
    Object action = Struct.getprop(abort, "action", null);
    return abort == null ? "its API has no operation that gives it up"
        : "call its " + Struct.getprop(abort, "op", null) + "("
            + (action == null ? "" : "Map.of(\"$action\", \"" + action + "\")") + ") to give it up";
  }

  // A slot's own session token; `rather` is what to do with an entity's.
  private static Map<String, Object> slotToken(Context ctx, Object given, String rather) {
    if (!(given instanceof Map) || !BinarySession.TOKEN.equals(Struct.getprop(given, "binary$"))) {
      throw invalid(ctx, "it is not an upload session's");
    }
    if (!(Struct.getprop(given, "slot") instanceof String)) {
      throw invalid(ctx, "it is of an entity that is itself a session: " + rather);
    }
    return (Map<String, Object>) given;
  }

  private static URI tokenUrl(Context ctx, Map<String, Object> token) {
    URI url = token.get("url") instanceof String ? parsed(token.get("url")) : null;
    if (url == null || !List.of("http", "https").contains(url.getScheme())) {
      throw invalid(ctx, "its URL is not one of http or https");
    }
    if (url.getRawUserInfo() != null) {
      throw invalid(ctx, "its URL holds a user name or a password");
    }
    return url;
  }

  // A token the caller kept, checked against the call that would use it.
  static Map<String, Object> resumed(Context ctx, Object given, BinaryDelegate.Call call,
      List<Object> dialects) {
    Map<String, Object> token = slotToken(ctx, given, "give it to that entity's resume()");
    if (!call.name().equals(token.get("entity")) || !call.slot().equals(token.get("slot"))) {
      throw invalid(ctx, "it is for another entity or slot");
    }
    if (!dialects.contains(token.get("dialect"))) {
      throw invalid(ctx, dialects.isEmpty() ? "what it is given to is not written in an upload "
          + "session" : "it is for another kind of upload session");
    }
    if (!Transfer.sameMatch(ctx, token.get("match"), call.match())) {
      throw invalid(ctx, "it is for another record");
    }
    if (!BinarySession.whole(token.get("offset")) || !BinarySession.whole(token.get("size"))
        || number(token, "size") < number(token, "offset")) {
      throw invalid(ctx, "it holds no whole offset within a whole size");
    }
    Object sha = token.get("sha256");
    if (sha != null && !(sha instanceof String
        && BinarySession.DIGEST.matcher((String) sha).matches())) {
      throw invalid(ctx, "it holds a digest that is no SHA-256");
    }
    String url = tokenUrl(ctx, token).toString();
    if (call.far() != null && !url.equals(call.far().url())) {
      throw invalid(ctx, "it is of a session at another link");
    }
    LinkRequest.End end = endOf(token.get("expires"));
    if (end != null && end.at() <= System.currentTimeMillis()) {
      ((BinaryFeature) ctx.client.binaryFeature()).dropSession(url);
      throw ctx.makeError("binary_session_expired", "The upload session ended at " + end.text()
          + ": open a new one.");
    }
    Map<String, Object> checked = new LinkedHashMap<>(token);
    checked.put("url", url);
    return checked;
  }

  static long number(Map<String, Object> token, String name) {
    return ((Number) token.get(name)).longValue();
  }

  // The link that a token stands for, with the headers that the model states:
  // what an answer stated is no part of a token.
  static LinkRequest.Link tokenLink(Map<String, Object> token, Map<String, Object> fact, URI from) {
    LinkRequest.Link link = new LinkRequest.Link();
    link.url = parsed(token.get("url"));
    link.from = from;
    link.fact = fact;
    link.headers = LinkRequest.headerTexts(Struct.getprop(fact.get("send"), "headers"));
    if (token.get("completes") instanceof Map) {
      link.completes = new LinkedHashMap<>((Map<String, Object>) token.get("completes"));
    }
    return link;
  }

  // What an upload session's dialect puts on the wire at a URL, by its plugin.
  // It is asked for before any request, so that a file which it cannot take opens
  // no session. The source is null where the call was given up on.
  static BinaryFeature.LinkDialect dialect(BinaryFeature feature, BinaryDelegate.Call call,
      Map<String, Object> fact, BinarySourceBase source, Long size) {
    BinaryFeature.LinkDialect dialect = (BinaryFeature.LinkDialect) feature.plugin(call,
        BinarySession.plugin(fact.get("session")), "This upload session");
    if (source == null) {
      return dialect;
    }
    String why = size == null && dialect.sized() ? "put() needs the size of what it sends to this "
        + "upload session: give a source that knows it, or the size option."
        : size != null && 0 == size && !dialect.empty()
            ? "This upload session takes no empty file." : null;
    if (why != null) {
      throw call.entctx().makeError("binary_source_refused", why);
    }
    return dialect;
  }

  // One request at a session's URL, with a transfer record of its own: the call's
  // is the whole upload's, and `retry` reads here which request is an append.
  private static Response request(Context ctx, LinkRequest.Link link, BinaryFeature.Asked asked,
      BinarySourceBase source, Long size) {
    admit(ctx, link, asked.method(), null);
    boolean append = source != null;
    Map<String, Object> transfer = new LinkedHashMap<>();
    transfer.put("slot", ctx.transfer == null ? "" : ctx.transfer.get("slot"));
    transfer.put("direction", "write");
    transfer.put("via", "link");
    transfer.put("link", link.fact);
    transfer.put("leg", true);
    transfer.put("append", append);
    transfer.put("size", size);
    transfer.put("count", 0L);
    transfer.put("attempt", 0);

    Map<String, Object> headers = new LinkedHashMap<>();
    if (append) {
      headers.put("content-type", OCTET_MEDIA);
    }
    headers.putAll(link.headers);
    headers.remove("content-length");
    headers.putAll(asked.headers());
    Map<String, Object> given = new LinkedHashMap<>();
    given.put("method", asked.method());
    given.put("signal", ctx.ctrl.signal);
    given.put("transfer", transfer);
    given.put("headers", headers);

    BodyPlan plan = append ? new BodyPlan(new ArrayList<>(List.of(source)),
        String.valueOf(headers.get("content-type"))) : null;
    Response response;
    try {
      if (append) {
        MakeFetchDef.planBody(ctx, plan, given, transfer);
      }
      response = answered(ctx, ask(ctx, link, given));
    }
    catch (RuntimeException err) {
      throw plan != null && plan.failure != null && !ctx.ctrl.cancelled() ? plan.failure : err;
    }
    finally {
      if (append) {
        plan.release();
      }
    }
    noted(ctx, link, response);
    return response;
  }

  // The JSON of an answer as data, or null where it holds none, or more than is
  // read of one.
  private static Object jsonOf(Response response) {
    String type = Response.headerValue(response.headers, "content-type");
    return !type.isEmpty() && !Media.isJsonMedia(type) ? null
        : Json.parseOrNull(Media.jsonText(ResultBody.boundedText(response, ANSWER_MAX)));
  }

  // What an answer says of the session, with its refusal as `err`.
  private record Reply(BinaryFeature.Told told, RuntimeException err, String after) {}

  /**
   * A session reached at the URL that an answer hands out. The dialect's plugin
   * says what each request is and reads what it is answered.
   */
  static final class LinkWay implements BinarySession.Way {
    private final BinaryFeature feature;
    private final Context ctx;
    private final BinaryDelegate.Call of;
    private final LinkRequest.Link link;
    private final BinaryFeature.LinkDialect dialect;
    private final Object match;
    private Long size;
    // Whether this call opened the session, and has not asked it a thing yet.
    private boolean opened;
    private LinkRequest.End ends;
    private boolean registered;
    // The answer by which the upload is complete, and the JSON that it held.
    Response last;
    Object answer;

    LinkWay(BinaryFeature feature, Context ctx, BinaryDelegate.Call call, LinkRequest.Link link,
        BinaryFeature.LinkDialect dialect, Long size, Map<String, Object> token) {
      this.feature = feature;
      this.ctx = ctx;
      this.of = call;
      this.link = link;
      this.dialect = dialect;
      this.match = token == null ? call.match() : token.get("match");
      this.size = size;
      this.opened = token == null;
      this.ends = token == null ? link.ends : endOf(token.get("expires"));
    }

    @Override
    public Context ctx() {
      return this.ctx;
    }

    @Override
    public String call() {
      return "put()";
    }

    @Override
    public boolean signals() {
      return this.dialect.signals();
    }

    @Override
    public long grain() {
      return this.dialect.grain();
    }

    @Override
    public long most() {
      return this.dialect.most();
    }

    @Override
    public boolean empty() {
      return this.dialect.empty();
    }

    @Override
    public BinarySession.Read offset() {
      Reply reply = ask("offset", this.dialect.offset(this.size), null);
      if (reply.err() != null) {
        throw reply.err();
      }
      BinaryFeature.Told told = reply.told();
      if (told.offset() < 0 || Transfer.UNFIT == told.size()) {
        throw BinarySession.unfit(this.ctx);
      }
      Long size = told.size() < 0 ? null : (Long) told.size();
      if (this.opened && 0 < told.offset()) {
        begun(told.offset(), size == null ? this.size : size, told.complete());
      }
      this.opened = false;
      this.size = this.size == null ? size : this.size;
      return new BinarySession.Read(told.offset(), size,
          told.limit() < 0 ? null : (Long) told.limit(), told.complete(), false);
    }

    // A session that the API hands out with bytes in it. Nothing shows whose they
    // are, so this file follows them only where the caller resumes it.
    private void begun(long offset, Long size, Boolean complete) {
      if (Boolean.TRUE.equals(complete) || (size != null && size <= offset)) {
        throw BinarySession.conflict(this.ctx, "held a whole file before this call sent any of its "
            + "own: ask the API for another session");
      }
      // No token goes without a size, and neither does the upload.
      if (size != null) {
        BinarySession.State state = new BinarySession.State();
        state.size = size;
        state.offset = offset;
        keep(state, true);
        throw BinarySession.conflict(this.ctx, "held " + offset + " bytes before this call sent "
            + "any: give token() as the resume option to go on from there, or end it with "
            + "client.binary.abort() and ask the API for another");
      }
    }

    @Override
    public BinarySession.Said append(BinarySession.Cursor cursor, long offset, long length,
        boolean last) {
      Reply reply = ask("append", this.dialect.append(offset, length, this.size, last),
          cursor.slice(offset, length));
      // An answer that does not say how far it got is as good as lost.
      return reply.err() == null && Transfer.UNFIT == reply.told().offset()
          ? new BinarySession.Said(-1, null, BinarySession.unfit(this.ctx), null)
          : new BinarySession.Said(reply.told().offset(), reply.told().complete(), reply.err(),
              reply.after());
    }

    @Override
    public void keep(BinarySession.State state) {
      keep(state, false);
    }

    // The slot's token from now on. It outlives the call, so its URL is masked
    // for as long as the client lives.
    private void keep(BinarySession.State state, boolean begun) {
      if (!this.registered) {
        this.registered = true;
        for (String form : Transfer.capabilityForms(this.ctx, this.link.url)) {
          this.ctx.utility.cleanAdd.apply(this.ctx, form);
        }
      }
      Map<String, Object> token = new LinkedHashMap<>();
      token.put("binary$", BinarySession.TOKEN);
      token.put("entity", this.of.name());
      token.put("slot", this.of.slot());
      token.put("dialect", this.link.fact.get("session"));
      token.put("match", this.match);
      token.put("url", this.link.url.toString());
      token.put("size", state.size);
      token.put("offset", state.offset);
      if (state.sha256 != null) {
        token.put("sha256", state.sha256);
      }
      if (this.ends != null) {
        token.put("expires", this.ends.text());
      }
      if (!this.link.completes.isEmpty()) {
        token.put("completes", this.link.completes);
      }
      this.feature.keepSession(this.of.owner(), this.of.slot(), token, begun);
    }

    // A refusal of the SDK's own ends the upload.
    private Reply ask(String phase, BinaryFeature.Asked asked, BinarySourceBase source) {
      Response response;
      try {
        response = request(this.ctx, this.link, asked, source, this.size);
      }
      catch (RuntimeException err) {
        if (BinarySession.refusal(err)) {
          throw err;
        }
        return new Reply(BinaryFeature.Told.NOTHING, err, null);
      }

      int status = response.status;
      Map<String, String> headers = BinarySession.headerMap(response.headers);
      boolean taken = (200 <= status && status < 300) || this.dialect.partial(status);
      Object record = taken && this.dialect.bodied() ? jsonOf(response) : null;
      BinaryFeature.Told told = this.dialect.told(
          new BinaryFeature.Answer(phase, status, headers, record, this.size));
      if (!taken) {
        return new Reply(told, failed(this.ctx, response, "The file could not be written in its "
            + "upload session", "binary_link_failed"), headers.get("retry-after"));
      }
      if (told.complete() != null ? told.complete()
          : this.size != null && told.offset() == this.size) {
        this.last = response;
        this.answer = this.dialect.bodied() ? record : jsonOf(response);
      }
      Fetcher.release(response);
      LinkRequest.End end = endOf(told.expires());
      this.ends = end == null ? this.ends : end;
      return new Reply(told, null, null);
    }
  }

  // The link that a token's session was handed out by, and the operation and the
  // point that state it.
  private record Handed(OpKey.Filed by, Map<String, Object> fact, Map<String, Object> point) {}

  // A session has no operation of its own to end it: one that hands it out says
  // whether it may be.
  private static Handed handedBy(Context ctx, Map<String, Object> token) {
    String entity = String.valueOf(token.get("entity"));
    List<Handed> ways = new ArrayList<>();
    Object ops = Struct.getpath(ctx.config, List.of("entity", entity, "op"));
    if (ops instanceof Map) {
      ((Map<String, Object>) ops).forEach((op, def) -> {
        for (Object point : IndirectPlugin.list(Struct.getprop(def, "points"))) {
          Object action = Struct.getprop(Struct.getprop(point, "select"), "$action", null);
          for (Object given : IndirectPlugin.list(Struct.getprop(point, "links"))) {
            Map<String, Object> fact = (Map<String, Object>) given;
            if ("write".equals(fact.get("dir")) && token.get("slot").equals(fact.get("slot"))
                && fact.get("session") != null
                && fact.get("session").equals(token.get("dialect"))) {
              ways.add(new Handed(new OpKey.Filed(op, (String) action), fact,
                  (Map<String, Object>) point));
            }
          }
        }
      });
    }
    if (ways.isEmpty()) {
      if (!"link".equals(entity) || !"".equals(token.get("slot"))
          || BinarySession.plugin(token.get("dialect")) == null) {
        throw invalid(ctx, "it is of no slot that this SDK writes in an upload session");
      }
      LinkRequest.directAllowed(ctx);
      return new Handed(null, IndirectPlugin.farFact("write", null, token.get("dialect")), null);
    }
    Object allowed = Option.option(ctx, Option.DERIVED.allowop);
    return ways.stream().filter((way) -> OpKey.opKeys(entity, way.by()).stream()
        .anyMatch((key) -> Option.allows(allowed, key))).findFirst().orElseThrow(() -> {
          OpKey.Filed by = ways.get(0).by();
          return ctx.makeError("point_op_allow", "Operation \"" + by.op()
              + (by.action() == null ? "" : ":" + by.action()) + "\" not allowed by SDK option "
              + Option.path("allow.op") + " value: \""
              + Option.allowText(Option.option(ctx, Option.OPTION.get("allow.op"))) + "\"");
        });
  }

  // Ends an upload session at its URL, by a request of no operation.
  static void abandon(Context root, Object given, Map<String, Object> ctrl) {
    BinaryFeature feature = (BinaryFeature) root.client.binaryFeature();
    Map<String, Object> transfer = new LinkedHashMap<>(
        Map.of("slot", "", "direction", "write", "count", 0L));
    LinkRequest.hookless(root, ctrl, transfer, (ctx) -> {
      if (Boolean.FALSE.equals(feature.options().get("write"))) {
        throw BinaryFeature.denied(ctx, "write");
      }
      Map<String, Object> token = new LinkedHashMap<>(slotToken(ctx, given, ending(ctx, given)));
      Handed handed = handedBy(ctx, token);
      ctx.point = handed.point();
      token.put("url", tokenUrl(ctx, token).toString());
      LinkRequest.Link link = tokenLink(token, handed.fact(),
          parsed(Option.option(ctx, Option.OPTION.get("base"))));
      BinaryFeature.LinkDialect dialect = dialect(feature,
          new BinaryDelegate.Call(null, ctx, "", "direct", Map.of(), "write"), link.fact, null, null);
      Response response = request(ctx, link, dialect.abandon(), null, null);
      int status = response.status;
      if (!(200 <= status && status < 300) && !ENDED.contains(status)) {
        throw failed(ctx, response, "The upload session could not be ended", "binary_link_failed");
      }
      Fetcher.release(response);
      feature.dropSession(link.url.toString());
    });
  }
}
