package JAVAPACKAGE.feature.binary.plugin.resume;

import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Supplier;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Transfer;

/**
 * The binary feature's resume plugin: a save() that survives a broken body,
 * asked again from the verified offset with If-Range, appended where the
 * answer is the same version, restarted from zero where it is not, and never
 * a file that joins one version to another. Runs in the receive step, so the
 * operation is still one. Everything it needs of the feature arrives in the
 * call's ResumeEnv.
 */
@SuppressWarnings({"unchecked"})
public final class ResumePlugin implements BinaryFeature.Resumes {

  public static final ResumePlugin PLUGIN = new ResumePlugin();

  private static final long ATTEMPTS = 5;

  private static final int CHUNK = 65536;

  // Failures another attempt cannot mend.
  private static final List<String> FINAL = List.of("binary_truncated", "binary_too_large",
      "binary_digest_mismatch", "binary_type_unexpected", "binary_changed",
      "binary_range_ignored", "binary_resume_invalid", "binary_path_refused", "binary_exists",
      "request_aborted", "request_status", "binary_link_refused", "binary_link_missing",
      "binary_link_expired", "binary_link_failed");

  private static final Pattern STRONG = Pattern.compile("^\"[^\"]*\"$");

  private static final Pattern SHA256 = Pattern.compile("^[A-Za-z0-9+/]{43}=$");

  private ResumePlugin() {}

  @Override
  public String name() {
    return "resume";
  }

  // Only a strong validator names one version of a file.
  static boolean strong(Object etag) {
    return etag instanceof String && STRONG.matcher(((String) etag).trim()).matches();
  }

  private static String header(Response res, String name) {
    return Response.headerValue(res == null ? null : res.headers, name);
  }

  // A partial answer that continues a partial file: the same strong
  // validator, from the offset, to the end of the file. The file's length, or
  // null where it does not continue; one not yet known is the answer's.
  static Long continues(Response res, long offset, Long total, String etag) {
    long[] range = Transfer.contentRange(header(res, "content-range"));
    if (res == null || 206 != res.status || !strong(etag)
        || !header(res, "etag").trim().equals(etag) || range == null || range[0] != offset) {
      return null;
    }
    long end = total != null ? total : 0 <= range[2] ? range[2] : range[1] + 1;
    return (total == null || range[2] == total) && range[1] == end - 1 ? (Long) end : null;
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
      return ((List<Object>) val).stream().map(ResumePlugin::copy).toList();
    }
    return val;
  }

  private static boolean whole(Object n) {
    if (n instanceof Integer || n instanceof Long || n instanceof Short) {
      return true;
    }
    if (n instanceof Double || n instanceof Float) {
      double d = ((Number) n).doubleValue();
      return Math.floor(d) == d && Math.abs(d) <= 9007199254740991d;
    }
    return false;
  }

  private static SdkError invalid(Context ctx, String why) {
    return ctx.makeError("binary_resume_invalid", "The resume token does not fit this download: "
        + why + ".");
  }

  // A link signed anew names its file by another query. The token an error
  // carries holds the masked text of its URL.
  private static boolean sameLink(Context ctx, Object held, String url) {
    if (held == null || url == null) {
      return held == null && url == null;
    }
    if (held.equals(url) || held.equals(ctx.utility.clean.apply(ctx, url))) {
      return true;
    }
    try {
      URI a = Fetcher.resolveLocation(null, String.valueOf(held));
      URI b = Fetcher.resolveLocation(null, url);
      return Transfer.origin(a).equals(Transfer.origin(b))
          && a.getRawPath().equals(b.getRawPath());
    }
    catch (IllegalArgumentException err) {
      return false;
    }
  }

  // A token the caller kept, checked against the call that would use it.
  @Override
  public Map<String, Object> check(Context ctx, Object given, BinaryDelegate.Call call) {
    if (!(given instanceof Map) || !"resume".equals(((Map<String, Object>) given).get("binary$"))) {
      throw invalid(ctx, "it is not a resume token");
    }
    Map<String, Object> token = (Map<String, Object>) given;
    if (!call.name().equals(token.get("entity")) || !call.slot().equals(token.get("slot"))) {
      throw invalid(ctx, "it is for another entity or slot");
    }
    Object match = token.get("match") instanceof Map ? token.get("match") : Map.of();
    if (!Transfer.sameMatch(ctx, match, call.match())) {
      throw invalid(ctx, "it is for another record");
    }
    if (!sameLink(ctx, token.get("url"), call.far() == null ? null : call.far().url())) {
      throw invalid(ctx, "it is for a file at another link");
    }
    if (!strong(token.get("etag"))) {
      throw invalid(ctx, "it holds no strong validator");
    }
    Object offset = token.get("offset");
    Object size = token.get("size");
    if (!whole(offset) || !whole(size) || ((Number) offset).longValue() < 1
        || ((Number) size).longValue() <= ((Number) offset).longValue()) {
      throw invalid(ctx, "its offset is not within its size");
    }
    if (!(token.get("sha256") instanceof String)
        || !SHA256.matcher((String) token.get("sha256")).matches()) {
      throw invalid(ctx, "it does not bind its partial file's content");
    }
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("binary$", "resume");
    out.put("entity", token.get("entity"));
    out.put("match", copy(match));
    out.put("slot", token.get("slot"));
    out.put("part", String.valueOf(token.get("part")));
    out.put("offset", ((Number) offset).longValue());
    out.put("size", ((Number) size).longValue());
    out.put("etag", token.get("etag"));
    out.put("sha256", token.get("sha256"));
    return out;
  }

  @Override
  public void receive(BinaryFeature.ResumeEnv env, Context ctx, Response response,
      Map<String, Object> transfer, BinaryFeature.Expect expect, BinaryFeature.PartSink out) {
    new Run(env, ctx, response, transfer, expect, out).receive();
  }

  private static String code(Object err) {
    return err instanceof SdkError ? ((SdkError) err).code : null;
  }

  // One save()'s receive step, its state carried across attempts.
  private static final class Run {
    private final BinaryFeature.ResumeEnv env;
    private final Context ctx;
    private final Map<String, Object> transfer;
    private final BinaryFeature.PartSink out;
    private final Map<String, Object> opts;
    private final boolean restart;
    private final long attempts;
    private final Map<String, Object> from;
    private final Set<Object> shorts = Collections.newSetFromMap(new IdentityHashMap<>());
    private final Set<Response> released = Collections.newSetFromMap(new IdentityHashMap<>());

    private Response res;
    private BinaryFeature.Expect expect;
    private String etag;
    private Long total;
    private String[] digest;
    private long offset = 0;
    private BinaryFeature.Hasher hash;
    // A continuation's own digest: of its part, never of the file.
    private String[] partDigest;
    private BinaryFeature.Hasher partHash;

    Run(BinaryFeature.ResumeEnv env, Context ctx, Response response,
        Map<String, Object> transfer, BinaryFeature.Expect expect, BinaryFeature.PartSink out) {
      this.env = env;
      this.ctx = ctx;
      this.transfer = transfer;
      this.out = out;
      this.opts = env.options() == null ? Map.of() : env.options();
      this.from = transfer.get("resumeFrom") instanceof Map
          ? (Map<String, Object>) transfer.get("resumeFrom") : null;
      // A range the caller asked for is one answer, never resumed.
      long n = Transfer.numericOption(this.opts.get("attempts"), ATTEMPTS);
      this.attempts = transfer.get("range") != null && this.from == null ? 1 : n < 1 ? ATTEMPTS : n;
      this.restart = !Boolean.FALSE.equals(this.opts.get("restart"));
      this.res = response;
      this.expect = expect;
      this.etag = header(response, "etag").trim();
      this.total = expect.length();
      this.digest = expect.digest();
    }

    private BinaryFeature.Hasher hasher(String[] of) {
      return of == null ? null : this.env.hasher().apply(of[0]);
    }

    private boolean cancelled() {
      return this.ctx.ctrl != null && this.ctx.ctrl.cancelled();
    }

    private void tick() {
      Object tick = this.transfer.get("tick");
      if (tick instanceof Consumer) {
        ((Consumer<Boolean>) tick).accept(false);
      }
    }

    // A response's release runs once, whoever asks for it first.
    private void release(Response answer) {
      if (answer != null && this.released.add(answer)) {
        this.env.cancelBody().accept(answer);
      }
    }

    // An answer the loop leaves behind is let go as it is replaced.
    private void answer(Response next) {
      if (this.res != next) {
        release(this.res);
      }
      this.res = next;
    }

    // A final failure: the partial kept with its token where the caller asked
    // and a resume could continue it, else removed.
    private RuntimeException fail(Object failure) {
      RuntimeException err = Transfer.bodyFailure(this.ctx, failure instanceof Throwable
          ? (Throwable) failure : null, this.offset, this.total);
      release(this.res);
      // A partial is kept only while it holds exactly the bytes its token binds.
      boolean keep = Boolean.TRUE.equals(this.transfer.get("keepPartial")) && 0 < this.offset
          && this.offset == this.out.size() && strong(this.etag) && this.total != null
          && this.offset < this.total && !"binary_digest_mismatch".equals(code(err));
      if (keep) {
        this.out.keep();
        Map<String, Object> token = new LinkedHashMap<>();
        token.put("binary$", "resume");
        token.put("entity", this.env.entity());
        token.put("match", copy(this.env.match()));
        token.put("slot", this.transfer.get("slot"));
        token.put("part", this.out.part());
        token.put("offset", this.offset);
        token.put("size", this.total);
        token.put("etag", this.etag);
        token.put("sha256", this.out.sha256());
        if (this.env.url() != null) {
          token.put("url", this.env.url());
          for (String form : Transfer.capabilityForms(this.ctx, URI.create(this.env.url()))) {
            this.ctx.utility.cleanAdd.apply(this.ctx, form);
          }
        }
        this.env.keepToken().keep(token);
        if (err instanceof SdkError) {
          ((SdkError) err).resume = copy(token);
        }
      }
      else {
        this.out.abort();
        this.env.dropToken().accept(this.out.part());
      }
      throw err;
    }

    private RuntimeException notBase64(String algorithm) {
      return this.ctx.makeError("binary_digest_mismatch", "The server's " + algorithm
          + " digest is not a base64 value.");
    }

    // The Content-Digest a continuation offers, checked over its own bytes.
    private void partOf(Response answer) {
      String[] offered = !Transfer.contentCoding(answer.headers).isEmpty() || !this.env.digests()
          ? null : this.env.offeredDigest().apply(header(answer, "content-digest"));
      if (offered != null && offered[1] == null) {
        throw fail(notBase64(offered[0]));
      }
      this.partDigest = offered;
      this.partHash = hasher(offered);
    }

    // A whole answer (a 200) replaces whatever the partial held.
    private void whole(Response answer, BinaryFeature.Expect ex) {
      this.out.truncate();
      this.offset = 0;
      this.total = ex.length();
      this.digest = ex.digest();
      this.etag = header(answer, "etag").trim();
    }

    // A token's partial takes only its continuation, or a whole file where a
    // restart is allowed; anything else leaves it as it was.
    private void fromToken() {
      long fo = ((Number) this.from.get("offset")).longValue();
      long fs = ((Number) this.from.get("size")).longValue();
      String fe = String.valueOf(this.from.get("etag"));
      if (continues(this.res, fo, fs, fe) != null) {
        this.offset = fo;
        this.total = fs;
        String[] stated = (String[]) this.transfer.get("digest");
        this.digest = this.expect.coded() ? null : stated != null ? stated
            : this.env.offeredDigest().apply(header(this.res, "repr-digest"));
        if (this.digest != null && this.digest[1] == null) {
          throw fail(notBase64(this.digest[0]));
        }
        if (!this.env.digests()) {
          this.digest = null;
        }
        // Only a digest of the whole file can stand for it.
        if (this.digest == null && Boolean.TRUE.equals(this.opts.get("requireDigest"))) {
          release(this.res);
          this.out.keep();
          throw this.ctx.makeError("binary_digest_required", "The server offered no digest of "
              + "the whole file with the rest of it, and this SDK requires one (option "
              + this.env.optionPath("requireDigest") + ").");
        }
        partOf(this.res);
        this.transfer.put("restarted", false);
      }
      else if (206 == this.res.status || !this.restart) {
        release(this.res);
        this.out.keep();
        throw 206 == this.res.status ? invalid(this.ctx, "the server answered a range other "
            + "than the rest of the file") : !this.etag.equals(fe)
            ? this.ctx.makeError("binary_changed", "The file changed since the partial was kept.")
            : invalid(this.ctx, "the server answered the whole file where the rest was asked for");
      }
      else {
        try {
          whole(this.res, this.expect);
        }
        catch (RuntimeException err) {
          throw fail(err);
        }
        this.transfer.put("restarted", true);
      }
    }

    // One answer's body appended to the partial: null when it is whole. The
    // answer is let go however its body ends, before the rest is asked for.
    private Object drain() {
      Response answer = this.res;
      InputStream body = this.env.bodyOf().apply(answer);
      byte[] buf = new byte[CHUNK];
      try {
        for (int n = body.read(buf); 0 <= n; n = body.read(buf)) {
          if (0 == n) {
            continue;
          }
          if (this.total != null && this.total < this.offset + n) {
            throw this.ctx.makeError("binary_truncated", "The server sent more than the "
                + this.total + " bytes it declared.");
          }
          if (this.expect.cap() != null && this.expect.cap() < this.offset + n) {
            throw this.ctx.makeError("binary_too_large", "response: body is longer than "
                + this.expect.capName() + " (" + this.expect.cap() + " bytes)");
          }
          if (this.hash != null) {
            this.hash.update(buf, 0, n);
          }
          if (this.partHash != null) {
            this.partHash.update(buf, 0, n);
          }
          this.out.write(buf, 0, n);
          this.offset += n;
          this.transfer.put("count", this.offset);
          tick();
          if (cancelled()) {
            throw this.ctx.makeError("request_aborted", "The request was cancelled.");
          }
        }
      }
      catch (IOException | RuntimeException err) {
        return err;
      }
      finally {
        release(answer);
      }
      if (this.total != null && this.offset != this.total) {
        SdkError cut = this.ctx.makeError("binary_truncated", "The server sent " + this.offset
            + " of the " + this.total + " bytes it declared.");
        this.shorts.add(cut);
        return cut;
      }
      return null;
    }

    private boolean resumable(Object err) {
      return err != null && (this.shorts.contains(err) || code(err) == null
          || !FINAL.contains(code(err))) && !cancelled();
    }

    // The rest of the file asked again, from what is verified so far: by its
    // link where it has one, else through the transport seam, where retry,
    // timeout, netsim and the test mock all apply.
    private Object again() {
      String range = "bytes=" + this.offset + "-"
          + (this.total == null ? "" : String.valueOf(this.total - 1));
      Object linked = this.transfer.get("again");
      if (linked instanceof BiFunction) {
        try {
          return ((BiFunction<Context, Map<String, Object>, Response>) linked).apply(this.ctx,
              Map.of("range", range, "if-range", this.etag));
        }
        catch (RuntimeException err) {
          return err;
        }
      }
      Map<String, Object> def;
      try {
        def = this.ctx.utility.makeFetchDef.apply(this.ctx);
      }
      catch (RuntimeException err) {
        return err;
      }
      Map<String, Object> headers = new LinkedHashMap<>();
      if (def.get("headers") instanceof Map) {
        for (Map.Entry<?, ?> h : ((Map<?, ?>) def.get("headers")).entrySet()) {
          String name = String.valueOf(h.getKey());
          if (!"range".equalsIgnoreCase(name) && !"if-range".equalsIgnoreCase(name)) {
            headers.put(name, h.getValue());
          }
        }
      }
      headers.put("range", range);
      headers.put("if-range", this.etag);
      def.put("headers", headers);
      try {
        Object url = def.get("url");
        Supplier<Object> ask = () -> this.ctx.utility.fetcher.fetch(this.ctx,
            url instanceof String ? (String) url : "", def);
        Object got = ((Transfer.Ready) this.transfer.get("ready")).ask(this.ctx,
            String.valueOf(def.get("method")), ask);
        if (got instanceof Map) {
          Response next = new Response((Map<String, Object>) got);
          return next.err != null ? next.err : next;
        }
        return got instanceof RuntimeException ? got : null;
      }
      catch (RuntimeException err) {
        return err;
      }
    }

    void receive() {
      if (this.from != null) {
        fromToken();
      }

      this.hash = hasher(this.digest);
      if (this.hash != null && 0 < this.offset) {
        try (InputStream kept = this.out.read()) {
          byte[] buf = new byte[CHUNK];
          for (int n = kept.read(buf); 0 <= n; n = kept.read(buf)) {
            this.hash.update(buf, 0, n);
          }
        }
        catch (IOException err) {
          throw fail(err);
        }
      }
      this.transfer.put("total", this.total);
      this.transfer.put("count", this.offset);

      int attempt = ((Number) this.transfer.get("attempt")).intValue() + 1;
      this.transfer.put("attempt", attempt);
      for (Object failure = drain(); failure != null; failure = drain()) {
        if (!resumable(failure) || 0 == this.offset || !strong(this.etag)
            || this.attempts <= attempt) {
          throw fail(failure);
        }

        for (;;) {
          this.transfer.put("attempt", attempt + 1);
          Object got = again();
          attempt = ((Number) this.transfer.get("attempt")).intValue();
          if (!(got instanceof Response)) {
            if (this.attempts <= attempt || (got != null && !resumable(got))) {
              throw fail(got != null ? got : failure);
            }
            continue;
          }
          Response next = (Response) got;

          if (206 == next.status) {
            Long end = continues(next, this.offset, this.total, this.etag);
            if (end == null) {
              answer(next);
              throw fail(this.ctx.makeError("binary_truncated", "The server answered a resume "
                  + "with a range other than the rest of the file."));
            }
            answer(next);
            this.total = end;
            this.transfer.put("total", this.total);
            try {
              Transfer.answeredFile(this.ctx, next.headers,
                  !Boolean.FALSE.equals(this.opts.get("identity")),
                  (String) this.transfer.get("media"));
            }
            catch (RuntimeException err) {
              throw fail(err);
            }
            partOf(next);
            this.transfer.put("restarted", false);
            break;
          }

          if (200 == next.status) {
            String answered = header(next, "etag").trim();
            if (!this.restart && !answered.equals(this.etag)) {
              answer(next);
              throw fail(this.ctx.makeError("binary_changed", "The file changed during the "
                  + "download, and this SDK does not restart one (option restart: false)."));
            }
            BinaryFeature.Expect ex = null;
            Object asked = this.transfer.remove("range");
            try {
              ex = this.env.expect().expect(this.ctx, next, this.transfer);
            }
            catch (RuntimeException err) {
              answer(next);
              throw fail(err);
            }
            finally {
              if (asked != null) {
                this.transfer.put("range", asked);
              }
            }
            answer(next);
            this.partDigest = null;
            this.partHash = null;
            try {
              whole(next, ex);
            }
            catch (RuntimeException err) {
              // Raised as it is, past fail(): the answer in hand and the partial
              // are still let go.
              release(this.res);
              this.out.abort();
              this.env.dropToken().accept(this.out.part());
              throw err;
            }
            this.expect = ex;
            this.hash = hasher(this.digest);
            this.transfer.put("total", this.total);
            this.transfer.put("count", 0L);
            this.transfer.put("restarted", true);
            break;
          }

          answer(next);
          throw fail(this.ctx.makeError("binary_truncated", "The download broke at " + this.offset
              + (this.total == null ? "" : " of " + this.total)
              + " bytes, and a resume was answered with status " + next.status + "."));
        }
      }

      if (this.partHash != null && !this.partHash.digest().equals(this.partDigest[1])) {
        throw fail(this.ctx.makeError("binary_digest_mismatch", "The rest of the file does not "
            + "match its " + this.partDigest[0] + " digest."));
      }

      Map<String, Object> info = this.transfer.get("info") instanceof Map
          ? (Map<String, Object>) this.transfer.get("info") : new LinkedHashMap<>();
      this.transfer.put("info", info);
      if (this.hash != null) {
        if (!this.hash.digest().equals(this.digest[1])) {
          throw fail(this.ctx.makeError("binary_digest_mismatch", "The file does not match its "
              + this.digest[0] + " digest."));
        }
        info.put("digest", new LinkedHashMap<>(Map.of("algorithm", this.digest[0],
            "verified", true)));
      }
      else if (this.digest != null) {
        info.put("digest", new LinkedHashMap<>(Map.of("algorithm", this.digest[0],
            "verified", false)));
      }

      try {
        this.out.commit();
      }
      catch (RuntimeException err) {
        this.out.abort();
        throw err;
      }
      this.env.dropToken().accept(this.out.part());
    }
  }
}
