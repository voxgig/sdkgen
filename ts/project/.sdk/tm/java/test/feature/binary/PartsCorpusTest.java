package JAVAPACKAGE.sdktest;

// The shared cases of a file that an entity sends in numbered parts. Each runs on every
// upload of this SDK that it is for, with what it states in place of the model's facts.

import static JAVAPACKAGE.sdktest.BinaryTest.mapOf;
import static JAVAPACKAGE.sdktest.CorpusCase.bytesOf;
import static JAVAPACKAGE.sdktest.CorpusCase.changed;
import static JAVAPACKAGE.sdktest.CorpusCase.count;
import static JAVAPACKAGE.sdktest.CorpusCase.differs;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusCase.same;
import static JAVAPACKAGE.sdktest.CorpusCase.text;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.stream.Stream;

import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.feature.TestFeature;

@SuppressWarnings({"unchecked"})
public class PartsCorpusTest {

  private static final class PartsWorld extends PartsApi {
    PartsWorld(Map<String, Object> kase, String entity) {
      super(kase, entity);
    }

    private SdkEntity entity() throws Exception {
      return (SdkEntity) ACCESSOR.get(this.entity).invoke(this.client, new Object[] {null});
    }

    // A new client's entity stands for the upload that there is.
    @Override
    void begin() throws Exception {
      this.ent = entity();
      if (this.record != null) {
        this.ent.data(merged(this.opening, this.record));
      }
    }

    // In test mode a mock holds records of each entity that an upload's file can go to.
    @Override
    Map<String, Object> mocked(Map<String, Object> options) {
      Map<String, Object> out = merged(options);
      Map<String, Object> others = new LinkedHashMap<>();
      if (!Boolean.TRUE.equals(out.remove("empty"))) {
        Stream.of(this.complete, mapOf(this.facts, "slot")).map((op) -> op.get("entity"))
            .filter((name) -> name != null)
            .forEach((name) -> others.put((String) name, map("p1", map(), "p2", map())));
      }
      out.put("entity", others);
      return out;
    }

    private Map<String, Object> named(List<Object> names) {
      Map<String, Object> out = merged(this.opening);
      out.keySet().retainAll(names);
      return out;
    }

    private Object run(String op, Map<String, Object> args, Map<String, Object> ctrl)
        throws Exception {
      return BinaryTest.call(this.ent, op, new Class<?>[] {Map.class, Map.class}, args, ctrl);
    }

    @Override
    Object call(Map<String, Object> step, Map<String, Object> ctrl) throws Exception {
      String key = keyOf(this.entity).name();
      this.before = null;
      if ("open".equals(step.get("do"))) {
        this.record = null;
        run("create", (Map<String, Object>) changed(this.opening,
            step.getOrDefault("give", Map.of())), ctrl);
        this.record = this.record == null ? (Map<String, Object>) this.ent.data() : this.record;
        this.records.put(String.valueOf(this.record.get(this.field)), this.record);
        return null;
      }
      // A step can name another upload, by what it loads or by its match.
      Object other = merged(step.get("give"), step.get("match")).get(key);
      if (other != null) {
        this.record = merged(this.records.get(String.valueOf(other)), map(this.field, other));
      }
      switch (String.valueOf(step.get("do"))) {
        case "load":
          run("load", merged(named(argumentsFor(this.entity, "load")),
              map(key, this.record.get(this.field)), step.get("give")), ctrl);
          return null;
        case "give up":
          Map<String, Object> abort = mapOf(this.facts, "abort");
          run((String) abort.get("op"), merged(named(list(abort.get("args"))),
              abort.get("action") == null ? null : map("$action", abort.get("action"))), ctrl);
          return null;
        case "abort":
          this.client.binary.abort(this.last, ctrl);
          return null;
        default:
          return send(step, ctrl);
      }
    }

    private Object send(Map<String, Object> step, Map<String, Object> ctrl) throws Exception {
      if (step.get("token") != null) {
        this.ent = (SdkEntity) BinaryTest.call(entity(), "resume", new Class<?>[] {Object.class},
            changed(this.last, step.get("token")));
      }
      if (step.get("match") != null) {
        this.ent.match(merged(this.opening, this.ent.match(), step.get("match")));
      }
      if (step.get("data") != null) {
        this.ent.data((Map<String, Object>) changed(this.ent.data(), step.get("data")));
      }
      if (step.get("parts") != null) {
        mapOf(this.kase, "file").put("parts", step.get("parts"));
      }
      wire(wire().stream().map((one) -> (Map<String, Object>) one).flatMap(this::legs).toList());
      Object held = this.ent.data();
      Map<String, Object> source = mapOf(step, "source");
      Object bytes = bytesOf(this.kase, merged(map("from", 0, "size",
          mapOf(this.kase, "file").get("size")), source));
      if (source.get("name") != null) {
        bytes = this.client.binary.bytes(bytes,
            map("name", source.get("name"), "type", source.get("type")));
      }
      Map<String, Object> opts = (Map<String, Object>) step.get("opts");
      // The entity's own method names the class of what completes the file, which a case
      // can take away.
      Object answer = this.complete.isEmpty() ? this.client.binaryFeature().session(this.ent,
              this.client.getUtility().makeContext.apply(map("entity", this.ent),
                  this.client.getRootCtx()), Map.of("dialect", "parts")).send(bytes, opts, ctrl)
          : BinaryTest.call(this.ent, "send",
              new Class<?>[] {Object.class, Map.class, Map.class}, bytes, opts, ctrl);
      this.before = held;
      return answer;
    }

    // A link is asked for each part before its bytes go, and nothing completes an upload that
    // its last part ends.
    private Stream<Object> legs(Map<String, Object> one) {
      Map<String, Object> req = mapOf(one, "req");
      Object op = req.get("op");
      boolean linked = "link".equals(mapOf(this.part, "bytes").get("kind"));
      Map<String, Object> leg = merged(one, map("req", map("op", "leg", "part", req.get("part"),
          "headers", map("content-type", "#ANY"))));
      if ("complete".equals(op) && this.complete.isEmpty()) {
        return Stream.of();
      }
      return "leg".equals(op) ? Stream.of(leg) : linked && "part".equals(op)
          ? Stream.of(map("req", merged(req, map("op", "ask"))), leg)
          : Stream.of(merged(one, map("req", merged(req,
              map("op", linked || !"ask".equals(op) ? op : "part")))));
    }

    @Override
    Map<String, Object> token() throws Exception {
      return (Map<String, Object>) BinaryTest.call(this.ent, "token", new Class<?>[] {});
    }

    // What send() leaves: the token, the entity that it answers, and in test mode the file.
    @Override
    List<String> outcome(Map<String, Object> out, Object got, Map<String, Object> token)
        throws Exception {
      List<String> wrong = new ArrayList<>(
          differs(token, out.getOrDefault("token", CorpusCase.UNSAID), "the token"));
      if (member(out.get("token"), "offset") != null && !this.entries.isEmpty()) {
        long empty = count(mapOf(this.kase, "file").get("size"));
        int went = 0;
        for (int n = 0; n < parts().size(); n++) {
          went += count(valuesOf(n).get("offset")) < count(token.get("offset")) || 0 == empty
              ? 1 : 0;
        }
        is(wrong, "what the token lists", token.get("parts"),
            this.complete.get("list") == null || 0 == went ? null : this.entries.subList(0, went));
      }
      if (this.before != null) {
        answer(wrong, (SdkEntity) got, out.get("made"));
      }
      if (out.containsKey("slot")) {
        Map<String, Object> slot = mapOf(this.facts, "slot");
        Map<String, Object> want = merged(out.get("slot"));
        String of = (String) slot.getOrDefault("entity", this.entity);
        Object id = want.remove("id");
        id = id != null ? id : of.equals(this.entity) ? member(this.ent.data(), this.field) : "p1";
        TestFeature test = (TestFeature) this.client.features.stream()
            .filter((one) -> "test".equals(one.getName())).findFirst().orElseThrow();
        Object file = mapOf(mapOf(test.slots(), of), String.valueOf(id))
            .get(String.valueOf(slot.get("action")));
        is(wrong, "the file in the slot", file != null, out.get("slot") != null);
        wrong.addAll(differs(file, want, "the file in the slot"));
      }
      return wrong;
    }

    private void answer(List<String> wrong, SdkEntity got, Object named) {
      String other = (String) this.complete.get("entity");
      Map<String, Object> file = (Map<String, Object>) got.data();
      // The entity keeps its record where nothing that it sends answers one.
      Object own = this.complete.isEmpty() && this.part.get("entity") != null ? this.before
          : this.records.get(String.valueOf(file.get(this.field)));
      if (other == null) {
        is(wrong, "what send() answers", got == this.ent, true);
      }
      else {
        is(wrong, "the entity that send() answers", got.getName(), other);
        is(wrong, "the record of the upload", this.ent.data(), this.before);
      }
      if (named != null) {
        is(wrong, "the record of the file",
            file.get(keyOf(other == null ? this.entity : other).field()), named);
      }
      else {
        is(wrong, "the record of the file", file,
            this.made != null ? this.made : other == null ? own : file);
      }
    }

    private static void is(List<String> wrong, String what, Object value, Object want) {
      if (!same(value, want)) {
        wrong.add(what + " is " + text(value) + ", not " + text(want));
      }
    }
  }

  private static String missing(Map<String, Object> kase) {
    String lacks = CorpusSupport.lacksOf(kase, List.of("session-parts"));
    return lacks == null && PartsUploads.uploadsFor(kase).isEmpty()
        ? "an upload like " + text(mapOf(kase, "upload")) : lacks;
  }

  private static List<String> runCase(Map<String, Object> raw) {
    List<String> found = new ArrayList<>();
    for (String entity : PartsUploads.uploadsFor(raw)) {
      PartsUploads.stating(entity, raw, () -> {
        Map<String, Object> kase = (Map<String, Object>) CorpusCase.filledIn(raw,
            System.currentTimeMillis(), (word, n) -> PartsUploads.wordOf(entity, word, n));
        kase.put("origin", CorpusCase.ORIGIN);
        new PartsWorld(kase, entity).runSteps()
            .forEach((what) -> found.add(what + " (" + entity + ")"));
      });
    }
    return found;
  }

  @Test
  public void sharedCases() {
    CorpusSupport.runSection("parts", PartsCorpusTest::missing, PartsCorpusTest::runCase);
  }
}
