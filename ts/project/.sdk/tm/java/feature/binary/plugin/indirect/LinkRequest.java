package JAVAPACKAGE.feature.binary.plugin.indirect;

import java.net.URI;
import java.time.DateTimeException;
import java.time.Instant;
import java.time.LocalDate;
import java.time.LocalTime;
import java.time.ZoneOffset;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.time.temporal.TemporalAccessor;
import java.util.Collections;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Consumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.binary.BinarySession;
import JAVAPACKAGE.utility.CallerFetchError;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.MakeRequest;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.PrepareHeaders;
import JAVAPACKAGE.utility.ResultBody;
import JAVAPACKAGE.utility.Transfer;

/** A request at a link's URL: what it needs, how it goes out, and how it fails. */
@SuppressWarnings({"unchecked"})
final class LinkRequest {

  // A number this large is a time, in milliseconds or seconds: a smaller one is
  // how long the link lasts.
  private static final double EPOCH_MS = 1e12;
  private static final double EPOCH_S = 1e9;

  // The furthest time from 1970 that every SDK of an API can hold, in milliseconds.
  private static final double FURTHEST = 8.64e15;

  private static final Pattern COUNT = Pattern.compile("\\d+(?:\\.\\d+)?");
  private static final Pattern ISO = Pattern.compile("(\\d{4}-\\d\\d-\\d\\d)"
      + "(?:[Tt ](\\d\\d:\\d\\d(?::\\d\\d(?:\\.\\d+)?)?)\\s*(?:[Zz]|UTC|GMT|([+-]\\d\\d(?::?\\d\\d)?))?)?");
  private static final Pattern WEEKDAY = Pattern.compile("^[A-Za-z]+,\\s*");

  // The most of a time's text that Java reads: to the nanosecond.
  private static final int TIME_LENGTH = 18;

  private static final String PREFIX = "ProjectNameSDK: direct: ";

  private LinkRequest() {}

  /** When a link ends. `lasting` where it stated how long it lasts, not a time. */
  record End(long at, boolean lasting) {

    String text() {
      return Media.timeText(this.at);
    }

    boolean before(long ms) {
      return this.at - System.currentTimeMillis() < ms;
    }
  }

  /** The form that a link takes its file in: the fields it states, then the file. */
  record Form(Map<String, Object> fields, String file) {}

  /**
   * A place that a file moves to or from. Its fact is what the model says of
   * it: where in an answer each of its parts stands.
   */
  static final class Link {
    URI url;
    // The request that answered it, where there was one.
    URI from;
    boolean relative;
    Map<String, Object> fact = Map.of();
    // That of a file's one request. An upload session's have their own.
    String method;
    Map<String, Object> headers = new LinkedHashMap<>();
    Form form;
    // What the operation that ends a write takes from the link's answer.
    Map<String, Object> completes = Map.of();
    String[] digest;
    End ends;
    boolean used;
  }

  static Map<String, Object> headerTexts(Object given) {
    Map<String, Object> out = new LinkedHashMap<>();
    Map<String, Object> named = Plain.nameMap(given);
    if (named != null) {
      named.forEach((name, value) -> {
        if (value != null) {
          out.put(name.toLowerCase(Locale.ROOT), Plain.headerText(name, value));
        }
      });
    }
    return out;
  }

  static URI parsed(Object url) {
    try {
      return Fetcher.resolveLocation(null, String.valueOf(url));
    }
    catch (IllegalArgumentException err) {
      return null;
    }
  }

  // When a link ends: at a time, one without an offset taken as UTC, or after
  // a number of seconds from now. Null where what is stated is neither, or is a
  // time that no date holds.
  static End endOf(Object stated) {
    Object given = stated instanceof ZonedDateTime ? ((ZonedDateTime) stated).toOffsetDateTime()
        : stated;
    String text = given == null ? "" : given instanceof TemporalAccessor ? given.toString()
        : Plain.wireText(given).trim();
    Double at;
    if (given instanceof Date) {
      at = (double) ((Date) given).getTime();
    }
    else if (COUNT.matcher(text).matches()) {
      double count = Double.parseDouble(text);
      if (count < EPOCH_S) {
        return new End(System.currentTimeMillis() + (long) (1000 * count), true);
      }
      at = EPOCH_MS <= count ? count : 1000 * count;
    }
    else {
      at = timeOf(text);
    }
    return at == null || FURTHEST < Math.abs(at) ? null : new End(at.longValue(), false);
  }

  private static Double timeOf(String text) {
    try {
      Matcher iso = ISO.matcher(text);
      if (!iso.matches()) {
        String dated = WEEKDAY.matcher(text).replaceFirst("").replaceFirst("(?:UTC|Z)$", "GMT");
        return (double) Instant.from(DateTimeFormatter.RFC_1123_DATE_TIME.parse(dated)).toEpochMilli();
      }
      String time = iso.group(2) == null ? "00:00" : iso.group(2);
      return (double) LocalDate.parse(iso.group(1))
          .atTime(LocalTime.parse(time.substring(0, Math.min(TIME_LENGTH, time.length()))))
          .toInstant(iso.group(3) == null ? ZoneOffset.UTC : ZoneOffset.of(iso.group(3))).toEpochMilli();
    }
    catch (DateTimeException err) {
      return null;
    }
  }

  static SdkError aborted(Context ctx) {
    return ctx.makeError("request_aborted", "request aborted");
  }

  // What must hold before a request goes to a link's URL. `unfit` is what the
  // call itself has against the link.
  static void admit(Context ctx, Link link, String method, String unfit) {
    Transfer.registerCapability(ctx, link.url);
    Transfer.registerStated(ctx, link.headers);
    Transfer.registerStated(ctx, link.form == null ? null : link.form.fields());

    String refusal = Transfer.linkRefusal(ctx, link.from, link.url);
    String why = refusal == null ? unfit : refusal;
    if (why != null) {
      throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: " + why
          + ".");
    }
    Object allowed = Option.option(ctx, Option.DERIVED.allowmethod);
    // A HEAD asks for less than the GET does.
    if (!Option.allows(allowed, method)
        && !("HEAD".equals(method) && Option.allows(allowed, "GET"))) {
      throw ctx.makeError("spec_method_allow", "Method \"" + method + "\" not allowed by SDK option "
          + Option.path("allow.method") + " value: \""
          + Option.allowText(Option.option(ctx, Option.OPTION.get("allow.method"))) + "\"");
    }
    if (ctx.ctrl.cancelled()) {
      throw aborted(ctx);
    }
  }

  // Sends the request as direct() would to one of the API's origins, and bare to
  // any other.
  static Object ask(Context ctx, Link link, Map<String, Object> given) {
    String url = link.url.toString();
    return Origin.apiOrigin(ctx, url, link.fact) ? own(ctx, link.url, given)
        : Fetcher.bareRequest(ctx, url, given);
  }

  private static Object own(Context ctx, URI url, Map<String, Object> given) {
    Utility utility = ctx.utility;
    Map<String, Object> transfer = (Map<String, Object>) given.get("transfer");
    Map<String, Object> stated = (Map<String, Object>) given.get("headers");
    String path = url.getRawPath() + (url.getRawQuery() == null ? "" : "?" + url.getRawQuery());

    Map<String, Object> ctrl = new LinkedHashMap<>();
    ctrl.put("headers", ctx.ctrl.headers);
    ctrl.put("signal", ctx.ctrl.signal);
    Context made = utility.makeContext.apply(new LinkedHashMap<>(
        Map.of("opname", "direct", "ctrl", ctrl)), ctx.client.getRootCtx());
    made.out.put("direct", new LinkedHashMap<>(Map.of("path", path, "headers", stated)));

    Map<String, Object> sent = utility.prepareHeaders.apply(made);
    PrepareHeaders.dropHeaders(sent, List.of(BinarySession.keyHeader(ctx)));
    if ("read".equals(transfer.get("direction"))
        && Response.headerValue(sent, "accept").isEmpty()) {
      sent.put("accept", ctx.transfer.get("media"));
    }
    Map<String, Object> specmap = new LinkedHashMap<>();
    specmap.put("base", url.getScheme() + "://" + url.getRawAuthority());
    specmap.put("path", path);
    specmap.put("method", given.get("method"));
    specmap.put("headers", sent);
    specmap.put("step", "start");
    made.spec = new Spec(specmap);
    made.spec.followed = true;
    utility.prepareAuth.apply(made);

    Map<String, Object> def = new LinkedHashMap<>(utility.makeFetchDef.apply(made));
    Map<String, Object> headers = new LinkedHashMap<>((Map<String, Object>) def.get("headers"));
    PrepareHeaders.dropHeaders(headers, stated.keySet());
    headers.putAll(stated);
    transfer.put("names", PrepareHeaders.ownNames(made));
    def.putAll(given);
    def.put("headers", headers);
    return utility.fetcher.fetch(ctx, String.valueOf(def.get("url")), def);
  }

  // A transport that does not know of the signal may answer all the same.
  static Response answered(Context ctx, Object fetched) {
    if (ctx.ctrl.cancelled()) {
      Fetcher.release(fetched);
      throw aborted(ctx);
    }
    if (fetched == null) {
      throw ctx.makeError("request_no_response", "response: undefined");
    }
    if (!(fetched instanceof Map)) {
      throw ctx.makeError("request_invalid_response", "response: invalid type");
    }
    return new Response((Map<String, Object>) fetched);
  }

  // The call's result takes an answer without its body, which is the far end's.
  static void noted(Context ctx, Link link, Response response) {
    Transfer.registerLocation(ctx, link.url, Collections.singletonMap("headers", response.headers));
    ctx.result.status = response.status;
    ctx.result.statusText = response.statusText;
    Map<String, Object> bare = new LinkedHashMap<>();
    bare.put("status", response.status);
    bare.put("statusText", response.statusText);
    bare.put("headers", response.headers);
    ctx.response = new Response(bare);
  }

  // The error for a far end's refusal, with its status and the start of its text.
  static SdkError failed(Context ctx, Response response, String what, String code) {
    SdkError err = ctx.makeError(code, what + " (" + ResultBody.answerDetail(ctx, response) + ").");
    err.status = response.status;
    return err;
  }

  static void directAllowed(Context root) {
    if (!Option.allows(Option.option(root, Option.DERIVED.allowop), "direct")) {
      throw new SdkError("direct_allow", PREFIX + "operation not allowed by SDK option "
          + Option.path("allow.op") + " value: \""
          + Option.allowText(Option.option(root, Option.OPTION.get("allow.op"))) + "\"", null);
    }
  }

  // Runs a call that is no operation, so that has no hooks, and gives its
  // failure as direct() does.
  static void hookless(Context root, Map<String, Object> ctrl, Map<String, Object> transfer,
      Consumer<Context> run) {
    Map<String, Object> passed = new LinkedHashMap<>();
    if (ctrl != null) {
      passed.putAll(ctrl);
    }
    passed.put("transfer", transfer);
    Context ctx = root.utility.makeContext.apply(new LinkedHashMap<>(
        Map.of("opname", "direct", "ctrl", passed)), root);
    ctx.result = new Result(new LinkedHashMap<>());
    transfer.put("via", "link");
    try {
      run.accept(ctx);
      ctx.result.ok = true;
    }
    catch (RuntimeException thrown) {
      ctx.ctrl.err = refusal(ctx, MakeRequest.abortError(ctx, thrown));
      if (!Boolean.FALSE.equals(ctx.ctrl.throwing)) {
        throw ctx.ctrl.err;
      }
    }
  }

  // One of this call's own: what was thrown may be the caller's.
  private static SdkError refusal(Context ctx, RuntimeException thrown) {
    SdkError met = thrown instanceof SdkError ? (SdkError) thrown : new SdkError("", String.valueOf(
        thrown.getMessage() == null ? thrown : thrown.getMessage()), ctx);
    String msg = String.valueOf(met.msg);
    SdkError err = new SdkError(met.code, msg.startsWith(PREFIX) ? msg : PREFIX + msg, ctx);
    err.status = ctx.result.status;
    err.resume = ctx.utility.clean.apply(ctx, met.resume);
    err.timeout = ctx.utility.clean.apply(ctx, met.timeout);
    err.setStackTrace(thrown.getStackTrace());
    SdkError cleaned = (SdkError) ctx.utility.clean.apply(ctx, err);
    Throwable cause = CallerFetchError.of(ctx, thrown);
    if (cause != null) {
      cleaned.initCause(cause);
    }
    return cleaned;
  }
}
