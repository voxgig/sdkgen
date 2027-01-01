package JAVAPACKAGE.sdktest;

// The shared cases of a file that goes by a link which an answer hands out, and of
// one sent in an upload session at such a link: calls on a slot's handle.

import static JAVAPACKAGE.sdktest.CorpusCase.bytesOf;
import static JAVAPACKAGE.sdktest.CorpusCase.changed;
import static JAVAPACKAGE.sdktest.CorpusCase.count;
import static JAVAPACKAGE.sdktest.CorpusCase.differs;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusCase.signature;

import java.net.URI;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.sdktest.CorpusCase.Got;
import JAVAPACKAGE.sdktest.LinkSupport.LinkSlot;

@SuppressWarnings({"unchecked"})
public class LinkCorpusTest {

  private static final Map<String, String> SESSION_PLUGIN = Map.of("graph", "session-graph",
      "google", "session-google", "ietf", "session-rufh", "tus", "session-tus");

  private static final List<LinkSlot> SLOTS =
      LinkSupport.linkSlots(List.copyOf(SESSION_PLUGIN.keySet()));

  // A case runs on a slot of this SDK, with what the model is to say of its links.
  private static final class LinkWorld extends CorpusSupport {
    private final LinkSlot ref;
    private final List<Object> facts;
    private Object handle;
    // How many links the API gave, and the URL of the last.
    private int links = 0;
    private String url = "";

    LinkWorld(Map<String, Object> kase, LinkSlot ref, List<Object> facts) {
      super(kase);
      this.ref = ref;
      this.facts = facts;
    }

    // The point that a request calls: of the link, of a completion, or of the slot's own
    // operation.
    private Map<String, Object> pointOf(Object which) {
      if (which == null || "link".equals(which)) {
        return this.ref.point();
      }
      boolean complete = "complete".equals(which);
      Object action = complete ? member(this.ref.complete(), "action") : this.ref.slot();
      String op = complete ? String.valueOf(member(this.ref.complete(), "op"))
          : LinkSupport.directOps(this.ref).get(0);
      return BinaryTest.points(this.ref.entity(), op).stream().filter((point) ->
          (action == null ? "" : action).equals(BinaryTest.slotName(point))).findFirst()
          .orElseThrow();
    }

    // What the API answers with a record: the case's own, and in it each part of a
    // link where the model says that it stands, as the operation's answer holds it.
    @Override
    Map<String, Object> reply(Map<String, Object> req, Map<String, Object> res, Got got) {
      if (res.get("link") == null && res.get("record") == null) {
        return res;
      }
      Map<String, Object> point = pointOf(req.get("op"));
      Map<String, Object> record =
          merged(BinaryTest.params(point), map("id", "p1"), res.get("record"));
      Map<String, Object> headers = new LinkedHashMap<>();
      if (res.get("link") != null) {
        this.links++;
        Object fact = this.facts.get(0);
        Map<String, Object> parts = merged(map("url", member(this.kase.get("origin"), "far")
            + "/files/take?sig=" + signature(this.links)), res.get("link"));
        this.url = resolved(got.url(), parts.get("url"));
        parts.forEach((name, value) -> put(record, headers, member(fact, name), value));
        BinaryTest.mapOf(member(fact, "complete"), "fields").values()
            .forEach((path) -> put(record, headers, path, parts.get("part")));
      }
      boolean listed = "list".equals(this.ref.op()) && point == this.ref.point();
      return merged(map("status", res.get("status")), CorpusCase.recorded(point,
          listed ? new ArrayList<>(List.of(record)) : record, headers));
    }

    // By the platform, and not by the SDK's own rule, which the cases judge.
    private static String resolved(String from, Object given) {
      try {
        return URI.create(from).resolve(String.valueOf(given)).toString();
      }
      catch (IllegalArgumentException err) {
        return "";
      }
    }

    private static void put(Map<String, Object> record, Map<String, Object> headers, Object path,
        Object value) {
      if (!(path instanceof String) || value == null) {
        return;
      }
      if (((String) path).startsWith("header:")) {
        headers.put(((String) path).substring(7), value);
      }
      else {
        RunnerSupport.place(record, (String) path, value, true);
      }
    }

    @Override
    boolean check(Map<String, Object> want, Got got) {
      String api = member(this.kase.get("origin"), "api") + "/";
      Object method = want.get("method");
      if ("api".equals(want.get("to")) && want.get("url") == null
          && !"file".equals(want.get("op"))) {
        Map<String, Object> point = pointOf(want.get("op"));
        List<Object> parts = list(point.get("parts"));
        List<String> path = List.of(got.url().split("\\?", 2)[0]
            .substring(Math.min(api.length(), got.url().split("\\?", 2)[0].length())).split("/"));
        boolean fits = got.url().startsWith(api) && path.size() == parts.size();
        for (int i = 0; fits && i < parts.size(); i++) {
          fits = String.valueOf(parts.get(i)).startsWith("{") || parts.get(i).equals(path.get(i));
        }
        if (!fits) {
          note("wire", List.of("it goes to " + got.url() + ", not to " + parts));
        }
        method = method == null ? point.get("method") : method;
      }
      else {
        note("wire", differs(got.url(), want.get("url") == null ? this.url : want.get("url"),
            "its url"));
      }
      note("wire", differs(got.method(), method == null ? CorpusCase.UNSAID : method,
          "its method"));
      boolean bare = want.get("bare") == null ? !"api".equals(want.get("to"))
          : Boolean.TRUE.equals(want.get("bare"));
      Object body = want.containsKey("body") ? want.get("body") : bare ? "" : "#ANY";
      if (!"#ANY".equals(body) && !Arrays.equals(got.body(), bytesOf(this.kase, body))) {
        note("wire", List.of("its body of " + got.body().length + " byte(s) is not "
            + CorpusCase.text(body)));
      }
      return bare;
    }

    // In test mode a mock holds a record of the slot's entity, and a file in the slot.
    @Override
    Map<String, Object> mocked(Map<String, Object> options) {
      Map<String, Object> out = merged(options, map("binary", map()));
      Object file = out.remove("file");
      RunnerSupport.place(out, "entity." + this.ref.entity() + ".p1",
          merged(BinaryTest.params(this.ref.point()), out.remove("record")));
      if (file != null) {
        String slot = "".equals(this.ref.slot()) ? "$body" : this.ref.slot();
        ((Map<String, Object>) out.get("binary")).put(this.ref.entity(), map("p1", map(slot,
            map("type", member(file, "type"), "data", bytesOf(this.kase, member(file, "body"))))));
      }
      return out;
    }

    // The entity is one that names its record: that of a token, where there is one.
    @Override
    void begin() throws Exception {
      this.handle = null;
      this.ent = (SdkEntity) this.ref.at().accessor().invoke(this.client, new Object[] {null});
      if (this.last != null) {
        this.ent.match((Map<String, Object>) this.last.get("match"));
      }
      else if (!"record".equals(this.ref.kind())) {
        this.ent.data(BinaryArguments.held(this.ref.at()));
        this.ent.match(BinaryArguments.held(this.ref.at()));
      }
    }

    // The handle that a step calls: a link of the caller's own, by default the last, or the
    // slot by its link alone, but where the case is about one that an operation writes as well.
    private Object handleOf(Map<String, Object> step) throws Exception {
      if (step.get("own") != null) {
        Map<String, Object> opts = merged(map("url", this.url), step.get("own"));
        this.url = String.valueOf(opts.remove("url"));
        return this.client.binary.link(this.url, opts);
      }
      Map<String, Object> of = BinaryTest.mapOf(this.kase, "slot");
      List<Object> ways = this.facts.stream().map((fact) -> member(fact, "dir")).toList();
      return LinkSupport.handle(this.client, this.ent, this.ref, ways, of.get("session"),
          of.get("direct"));
    }

    @Override
    Object call(Map<String, Object> step, Map<String, Object> ctrl) throws Exception {
      Map<String, Object> opts = (Map<String, Object>) step.get("opts");
      // The last token, or else the last link's URL.
      Object token = changed(merged(map("url", this.url), this.last),
          step.getOrDefault("token", Map.of()));
      if ("abort".equals(step.get("do"))) {
        this.client.binary.abort(token, ctrl);
        return null;
      }
      if ("call".equals(step.get("do"))) {
        Map<String, Object> args = new LinkedHashMap<>(BinaryTest.params(this.ref.point()));
        String action = BinaryTest.slotName(this.ref.point());
        if (!"".equals(action)) {
          args.put("$action", action);
        }
        Object got = BinaryTest.call(this.ent, this.ref.op(),
            new Class<?>[] {Map.class, Map.class}, args, ctrl);
        this.ent = (SdkEntity) (got instanceof List ? list(got).get(0) : got);
        return null;
      }
      this.handle = handleOf(step);
      Class<?>[] plain = {Map.class, Map.class};
      if ("bytes".equals(step.get("do"))) {
        return BinaryTest.call(this.handle, "bytes", plain, opts, ctrl);
      }
      if ("link".equals(step.get("do"))) {
        Object link = BinaryTest.call(this.handle, "link",
            new Class<?>[] {String.class, Map.class, Map.class}, this.ref.way(), opts, ctrl);
        this.url = link == null ? this.url : String.valueOf(member(link, "url"));
        return link;
      }
      Object source = step.get("source");
      Object given = source instanceof String ? source
          : bytesOf(this.kase, source == null ? Map.of() : source);
      if (member(source instanceof Map ? source : null, "type") != null) {
        given = this.client.binary.bytes(given, map("type", member(source, "type")));
      }
      return BinaryTest.call(this.handle, "put", new Class<?>[] {Object.class, Map.class, Map.class},
          given, step.containsKey("token") ? merged(opts, map("resume", token)) : opts, ctrl);
    }

    private Map<String, Object> told(String what) throws Exception {
      return this.handle == null ? null
          : (Map<String, Object>) BinaryTest.call(this.handle, what, new Class<?>[] {});
    }

    @Override
    Map<String, Object> token() throws Exception {
      return told("token");
    }

    @Override
    List<String> outcome(Map<String, Object> out, Object got, Map<String, Object> token)
        throws Exception {
      Map<String, Object> is = map("link", got, "token", token, "info", told("info"),
          "record", this.ent.data());
      List<String> wrong = new ArrayList<>();
      is.forEach((name, value) -> wrong.addAll(
          differs(value, out.getOrDefault(name, CorpusCase.UNSAID), name)));
      byte[] read = got instanceof byte[] ? (byte[]) got : new byte[0];
      if (out.containsKey("bytes") && !Arrays.equals(read, bytesOf(this.kase, out.get("bytes")))) {
        wrong.add("the " + read.length + " byte(s) read are not " + CorpusCase.text(out.get("bytes")));
      }
      return wrong;
    }
  }

  // The slot that a case runs on: the first of its kind, by default of one whose link can
  // be asked for again, which no operation moves the bytes of. `apart` says whether its
  // own operation has another key than the one that hands out its link.
  private static LinkSlot slotOf(Map<String, Object> want) {
    // A link's form takes the encoder that only an SDK with such a body has.
    boolean forms = BinaryTest.utility().codec.get("multipart") != null;
    return SLOTS.stream().filter((ref) -> {
      Map<String, String> words = LinkSupport.wordsOf(ref, Map.of());
      return ref.way().equals(want.get("way"))
          && (want.get("kind") == null ? !"record".equals(ref.kind())
              : want.get("kind").equals(ref.kind()))
          && (want.get("method") == null || want.get("method").equals(ref.point().get("method")))
          && (want.get("direct") != null) == !LinkSupport.directOps(ref).isEmpty()
          && (!Boolean.TRUE.equals(want.get("complete")) || ref.complete() != null)
          && (!Boolean.TRUE.equals(want.get("form")) || forms)
          && (want.get("apart") == null || want.get("apart").equals(
              !words.get("SLOTOP").equals(words.get("LINKOP"))));
    }).findFirst().orElse(null);
  }

  private static String missing(Map<String, Object> kase) {
    Map<String, Object> want = BinaryTest.mapOf(kase, "slot");
    Object session = want.get("session");
    String lacks = CorpusSupport.lacksOf(kase, session == null ? List.of("indirect")
        : List.of("indirect", SESSION_PLUGIN.get(session)));
    return lacks == null && slotOf(want) == null ? "a slot like " + CorpusCase.text(want) : lacks;
  }

  private static List<String> runCase(Map<String, Object> raw) {
    Map<String, Object> want = BinaryTest.mapOf(raw, "slot");
    LinkSlot ref = slotOf(want);
    Map<String, Object> origin = merged(CorpusCase.ORIGIN, raw.get("origin"));
    Map<String, String> words = LinkSupport.wordsOf(ref, origin);
    long now = 1000 * (1 + System.currentTimeMillis() / 1000);
    Map<String, Object> kase = (Map<String, Object>)
        CorpusCase.filledIn(raw, now, (word, n) -> words.get(word));
    kase.put("origin", origin);
    List<Object> facts = new ArrayList<>();
    for (Object fact : kase.get("fact") instanceof List ? list(kase.get("fact"))
        : List.of(BinaryTest.mapOf(kase, "fact"))) {
      Map<String, Object> made = map("url", "link.href", "slot", ref.slot(), "dir", ref.way());
      if (want.get("session") != null) {
        made.put("session", want.get("session"));
      }
      if (Boolean.TRUE.equals(want.get("complete"))) {
        made.put("complete", ref.complete());
      }
      facts.add(merged(made, fact));
    }
    return LinkSupport.stating(ref, facts, () -> new LinkWorld(kase, ref, facts).runSteps());
  }

  @TestFactory
  List<DynamicTest> sections() {
    return List.of("link", "session").stream().map((name) -> DynamicTest.dynamicTest(name,
        () -> CorpusSupport.runSection(name, LinkCorpusTest::missing, LinkCorpusTest::runCase)))
        .toList();
  }
}
