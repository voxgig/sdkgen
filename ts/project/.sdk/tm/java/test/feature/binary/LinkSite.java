package JAVAPACKAGE.sdktest;

// What a case of a file that goes by a link has of its own: what the far ends answer, and
// the clients and handles that it makes.

import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusCase.signature;
import static org.junit.jupiter.api.Assertions.assertEquals;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.Callable;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.sdktest.LinkFar.Answer;
import JAVAPACKAGE.sdktest.LinkFar.Req;
import JAVAPACKAGE.sdktest.LinkSupport.LinkSlot;

@SuppressWarnings({"unchecked"})
final class LinkSite extends FarSite {

  private static final Pattern PART = Pattern.compile("bytes=(\\d+)-(\\d+)");

  @FunctionalInterface
  interface On {
    void run(LinkSite s) throws Exception;
  }

  // With no slot there is the storage alone, and `url` is a link at it that no operation
  // handed out.
  final LinkSlot ref;
  final String url;
  // What each link states beside its URL, or in its place, with `#SIG` for its signature.
  Map<String, Object> states = Map.of();
  // How many links were handed out before those of a plan.
  int before = 0;
  // The storage's answers, where a case has its own kind of them.
  Answer store = this::store;
  private final AtomicInteger links = new AtomicInteger();

  LinkSite(LinkSlot ref) throws Exception {
    this.ref = ref;
    begin(this::hand, (req) -> this.store.to(req));
    this.url = this.far.far + "/files/take?sig=" + signature(1);
    plan();
  }

  // Runs on a slot whose link states what the model says, or with `more` than its usual
  // places.
  static void on(LinkSlot ref, Map<String, Object> more, On run) throws Exception {
    Callable<Void> within = () -> {
      try (LinkSite s = new LinkSite(ref)) {
        run.run(s);
        assertEquals(List.of(), s.far.wrong());
      }
      return null;
    };
    if (ref == null) {
      within.call();
      return;
    }
    List<Object> own = list(ref.point().get("links")).stream().filter((link) ->
        ref.slot().equals(member(link, "slot")) && ref.way().equals(member(link, "dir"))).toList();
    Exception met = LinkSupport.stating(ref, more == null ? own : List.of(merged(map("url",
        "link.href", "expires", "link.until", "method", "link.method", "headers", "link.headers",
        "slot", ref.slot(), "dir", ref.way()), more)), () -> {
      try {
        within.call();
        return null;
      }
      catch (Exception err) {
        return err;
      }
    });
    if (met != null) {
      throw met;
    }
  }

  Object fact() {
    return list(this.ref.point().get("links")).stream().filter((link) ->
        this.ref.slot().equals(member(link, "slot"))).findFirst().orElseThrow();
  }

  // The usual answers from here on, and nothing has come yet.
  LinkSite plan() {
    this.far.plan();
    this.signal = new CompletableFuture<>();
    this.links.set(this.before);
    return this;
  }

  // What the API does with its nth request of this plan, or with any for 0.
  LinkSite api(int nth, Answer answer) {
    this.far.rule(false, nth, answer);
    return this;
  }

  LinkSite far(int nth, Answer answer) {
    this.far.rule(true, nth, answer);
    return this;
  }

  List<Req> asked() {
    return this.far.asked();
  }

  List<Req> took() {
    return this.far.took();
  }

  // How many requests came to the API, and to the storage.
  List<Integer> counts() {
    return List.of(asked().size(), took().size());
  }

  // The links that the storage was asked by, as the number in each one's signature.
  String sigs() {
    return String.join(",", took().stream().map((req) ->
        req.url.substring(req.url.indexOf(CorpusWire.STEM) + CorpusWire.STEM.length())).toList());
  }

  // How often the API is asked for a link: never where the record has it already.
  int asks() {
    return "record".equals(this.ref.kind()) ? 0 : 1;
  }

  // The API's usual answer: that of the operation that ends a write, or of the one that
  // hands a link out, with each part of the link where the model says that it stands.
  void hand(Req req) throws IOException {
    Object fact = fact();
    Map<String, Object> end = BinaryTest.mapOf(fact, "complete");
    for (Map<String, Object> point : BinaryTest.points(this.ref.entity(),
        String.valueOf(end.get("op")))) {
      if (Objects.equals(end.getOrDefault("action", ""), BinaryTest.slotName(point))
          && req.method.equals(point.get("method")) && req.url.split("\\?")[0].equals(path(point))) {
        said(req, point, merged(map("id", "p1"), BinaryTest.params(point)), Map.of());
        return;
      }
    }
    String sig = signature(this.links.incrementAndGet());
    Map<String, Object> record = merged(map("id", "p1"), BinaryTest.params(this.ref.point()));
    Map<String, Object> headers = new LinkedHashMap<>();
    merged(map("url", this.far.far + "/files/take?sig=#SIG"), this.states).forEach((name, value) -> {
      Object at = member(fact, name);
      Object given = value instanceof String ? ((String) value).replace("#SIG", sig) : value;
      if (at instanceof String && ((String) at).startsWith("header:")) {
        headers.put(((String) at).substring(7), given);
      }
      else if (at instanceof String) {
        RunnerSupport.place(record, (String) at, given, true);
      }
    });
    said(req, this.ref.point(), "list".equals(this.ref.op()) ? List.of(record) : record, headers);
  }

  private static String path(Map<String, Object> point) {
    StringBuilder out = new StringBuilder();
    list(point.get("parts")).forEach((part) ->
        out.append('/').append(String.valueOf(part).startsWith("{") ? "p1" : part));
    return out.toString();
  }

  static void said(Req req, Map<String, Object> point, Object record,
      Map<String, Object> headers) throws IOException {
    Map<String, Object> out = CorpusCase.recorded(point, record, headers);
    req.reply(200, BinaryTest.mapOf(out, "headers"),
        CorpusCase.text(member(out.get("body"), "json")));
  }

  // The storage's usual answer: to a GET the file, or the part of it that is asked for.
  void store(Req req) throws IOException {
    if (!"GET".equals(req.method)) {
      req.reply(200, map("etag", LinkFar.ETAG), "");
      return;
    }
    Object media = this.ref == null ? null : member(fact(), "media");
    Map<String, Object> headers = map("etag", LinkFar.ETAG, "content-type",
        (media == null ? "*/*" : String.valueOf(media)).replace("*/*", "application/octet-stream")
            .replace("/*", "/x-take"),
        "content-disposition", "attachment; filename=\"take.bin\"");
    byte[] file = LinkFar.file();
    Matcher part = PART.matcher(req.headers.getOrDefault("range", ""));
    if (!part.matches()) {
      req.reply(200, headers, file);
      return;
    }
    int from = Integer.parseInt(part.group(1));
    int to = Integer.parseInt(part.group(2));
    headers.put("content-range", "bytes " + from + "-" + to + "/" + file.length);
    req.reply(206, headers, Arrays.copyOfRange(file, from, to + 1));
  }

  ProjectNameSDK client() {
    return client(Map.of(), Map.of(), Map.of());
  }

  ProjectNameSDK client(Map<String, Object> binary) {
    return client(binary, Map.of(), Map.of());
  }

  // A project can start `retry`, so it is off where a case does not ask for it.
  ProjectNameSDK client(Map<String, Object> binary, Map<String, Object> feature,
      Map<String, Object> options) {
    return BinaryHardening.at(this.far.api, binary, merged(map("path",
        map("prefix", "", "suffix", ""), "headers", map("x-canary", CANARY, "cookie",
            "sid=" + CANARY)), options, map("feature", merged(CorpusSupport.featured("retry")
                ? map("retry", map("active", false)) : Map.of(), feature))));
  }

  // A client in test mode, whose slot holds the file.
  ProjectNameSDK offline(Map<String, Object> net) {
    Map<String, Object> given = map("net", net);
    if (this.ref != null) {
      Object media = member(fact(), "media");
      Map<String, Object> file = map("data", LinkFar.file(), "type", media == null
          || String.valueOf(media).contains("*") ? "application/octet-stream" : media);
      given.put("entity", map(this.ref.entity(), map("p1", merged(map("id", "p1"),
          BinaryTest.params(this.ref.point())))));
      given.put("binary", map(this.ref.entity(), map("p1", map(
          "".equals(this.ref.slot()) ? "$body" : this.ref.slot(), file))));
    }
    return ProjectNameSDK.testSDK(given, RunnerSupport.atPath(
        map("feature", map("binary", map("active", true)))));
  }

  // What the mock holds in the slot.
  Map<String, Object> slot(ProjectNameSDK client) {
    return BinaryTest.mapOf(member(member(mock(client).slots(), this.ref.entity()), "p1"),
        this.ref.slot());
  }

  /** An entity, and the handle of a slot or a link that moves its file. */
  record Moves(SdkEntity ent, Object handle) {

    byte[] bytes() throws Exception {
      return bytes(null);
    }

    byte[] bytes(Map<String, Object> ctrl) throws Exception {
      return (byte[]) call("bytes", null, ctrl);
    }

    InputStream stream() throws Exception {
      return (InputStream) call("stream", null, null);
    }

    Object call(String name, Object opts, Object ctrl) throws Exception {
      return BinaryTest.call(this.handle, name, new Class<?>[] {Map.class, Map.class}, opts, ctrl);
    }

    private Object call(String name, Object given, Object opts, Object ctrl) throws Exception {
      return BinaryTest.call(this.handle, name,
          new Class<?>[] {Object.class, Map.class, Map.class}, given, opts, ctrl);
    }

    Object pipe(Object sink) throws Exception {
      return call("pipe", sink, null, null);
    }

    Object save(Path path) throws Exception {
      return save(path, null, null);
    }

    Object save(Path path, Map<String, Object> opts, Map<String, Object> ctrl) throws Exception {
      return call("save", path, opts, ctrl);
    }

    Object saveInto(Path dir) throws Exception {
      return call("saveInto", dir, null, null);
    }

    Object put(Object source) throws Exception {
      return put(source, null, null);
    }

    Object put(Object source, Map<String, Object> opts) throws Exception {
      return put(source, opts, null);
    }

    Object put(Object source, Map<String, Object> opts, Map<String, Object> ctrl)
        throws Exception {
      return call("put", source, opts, ctrl);
    }

    Map<String, Object> link(String way) throws Exception {
      return (Map<String, Object>) BinaryTest.call(this.handle, "link",
          new Class<?>[] {String.class, Map.class, Map.class}, way, null, null);
    }

    Map<String, Object> info() throws Exception {
      return (Map<String, Object>) BinaryTest.call(this.handle, "info", new Class<?>[] {});
    }

    Map<String, Object> token() throws Exception {
      return (Map<String, Object>) BinaryTest.call(this.handle, "token", new Class<?>[] {});
    }
  }

  private static SdkEntity entity(LinkSlot ref, ProjectNameSDK client) throws Exception {
    return (SdkEntity) ref.at().accessor().invoke(client, new Object[] {null});
  }

  // What a plain call of the operation that hands the link out answers, or the first of it.
  static SdkEntity record(LinkSlot ref, ProjectNameSDK client) throws Exception {
    String action = BinaryTest.slotName(ref.point());
    Object got = BinaryTest.call(entity(ref, client), ref.op(),
        new Class<?>[] {Map.class, Map.class}, merged(map("id", "p1"),
            BinaryTest.params(ref.point()), "".equals(action) ? Map.of()
                : map("$action", action)), null);
    return (SdkEntity) (got instanceof List ? list(got).get(0) : got);
  }

  // An entity that has what the slot's link comes from, and the slot's handle.
  static Moves moves(LinkSlot ref, ProjectNameSDK client) throws Exception {
    SdkEntity ent;
    if ("record".equals(ref.kind())) {
      ent = record(ref, client);
    }
    else {
      ent = entity(ref, client);
      ent.data(BinaryArguments.held(ref.at()));
      ent.match(BinaryArguments.held(ref.at()));
    }
    return new Moves(ent, "".equals(ref.slot())
        ? BinaryTest.call(ent, "binary", new Class<?>[] {})
        : BinaryTest.call(ent, "binary", new Class<?>[] {String.class}, ref.slot()));
  }

  // The same here, where the call that answers a record is no part of a case.
  Moves on(ProjectNameSDK client) throws Exception {
    Moves[] made = new Moves[1];
    this.far.aside(() -> made[0] = moves(this.ref, client));
    this.links.set(this.before);
    return made[0];
  }

  // A file at this case's link, which no operation handed out.
  Moves own(ProjectNameSDK client, Object... opts) {
    return new Moves(null, client.binary.link(this.url, map(opts)));
  }

  // The bodies of the storage's answers from now on, each of which knows whether it is let go.
  List<Let> bodies(ProjectNameSDK client) {
    List<Let> out = Collections.synchronizedList(new ArrayList<>());
    wrapped(client, (fetch, ctx, url, def) -> {
      Map<String, Object> answer = (Map<String, Object>) fetch.fetch(ctx, url, def);
      if (!url.startsWith(this.far.far)) {
        return answer;
      }
      Object body = answer.get("body");
      byte[] bytes = body instanceof InputStream ? ((InputStream) body).readAllBytes()
          : body == null ? new byte[0] : String.valueOf(body).getBytes(StandardCharsets.UTF_8);
      Let let = new Let(bytes);
      out.add(let);
      return merged(answer, map("body", let));
    });
    return out;
  }
}
