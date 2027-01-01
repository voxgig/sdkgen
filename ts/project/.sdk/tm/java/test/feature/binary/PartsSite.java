package JAVAPACKAGE.sdktest;

// One upload of this SDK, by its model and what a case states in its place, with the far
// ends that take its file and the clients that send it.

import static JAVAPACKAGE.sdktest.BinaryTest.has;
import static JAVAPACKAGE.sdktest.BinaryTest.mapOf;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusSupport.featured;
import static JAVAPACKAGE.sdktest.PartsUploads.factsOf;
import static JAVAPACKAGE.sdktest.PartsUploads.keyOf;
import static JAVAPACKAGE.sdktest.PartsUploads.openingOf;
import static JAVAPACKAGE.sdktest.PartsUploads.pointsOf;
import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.function.UnaryOperator;
import java.util.stream.Stream;

import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.sdktest.LinkFar.Answer;
import JAVAPACKAGE.sdktest.LinkFar.Req;

@SuppressWarnings({"unchecked"})
final class PartsSite extends FarSite {

  @FunctionalInterface
  interface On {
    void run(PartsSite s) throws Exception;
  }

  /** An entity that stands for an upload. */
  record Up(SdkEntity ent) {

    Object send(Object source) throws Exception {
      return send(source, null);
    }

    Object send(Object source, Map<String, Object> ctrl) throws Exception {
      return BinaryTest.call(this.ent, "send",
          new Class<?>[] {Object.class, Map.class, Map.class}, source, null, ctrl);
    }

    Object run(String op, Map<String, Object> args) throws Exception {
      return BinaryTest.call(this.ent, op, new Class<?>[] {Map.class, Map.class}, args, null);
    }

    Map<String, Object> token() throws Exception {
      return (Map<String, Object>) BinaryTest.call(this.ent, "token", new Class<?>[] {});
    }

    Up resume(Object token) throws Exception {
      return new Up((SdkEntity) BinaryTest.call(this.ent, "resume",
          new Class<?>[] {Object.class}, token));
    }

    Map<String, Object> data() {
      return (Map<String, Object>) this.ent.data();
    }

    Map<String, Object> match() {
      return (Map<String, Object>) this.ent.match();
    }
  }

  final String entity;
  final long part;
  final Map<String, Object> opening;
  final PartsFar parts = new PartsFar(this);
  volatile long size;
  // What each part's record has beside its own, and an upload's in the answer to a kind.
  volatile Map<String, Object> more = Map.of();
  volatile Map<String, Object> tells = Map.of();

  private PartsSite(String entity, Map<String, Object> kase) throws Exception {
    this.entity = entity;
    this.size = CorpusCase.count(mapOf(kase, "file").get("size"));
    this.part = CorpusCase.count(mapOf(kase, "file").get("part"));
    this.opening = openingOf(entity, kase);
    begin(this.parts::hand, this.parts::store);
  }

  // Runs with what a case states in place of the facts of the model.
  static void on(String entity, Map<String, Object> kase, On run) throws Exception {
    stating(entity, kase, () -> {
      try (PartsSite s = new PartsSite(entity, kase)) {
        run.run(s);
        assertEquals(List.of(), s.far.wrong());
      }
    });
  }

  private static void stating(String entity, Map<String, Object> kase, BinaryTest.Run run)
      throws Exception {
    List<Exception> met = new ArrayList<>();
    PartsUploads.stating(entity, kase, () -> {
      try {
        run.run();
      }
      catch (Exception err) {
        met.add(err);
      }
    });
    if (!met.isEmpty()) {
      throw met.get(0);
    }
  }

  // Each entity of this SDK that is an upload in parts.
  static List<String> uploads() {
    return PartsUploads.ACCESSOR.keySet().stream()
        .filter((name) -> "parts".equals(factsOf(name).get("dialect"))).sorted().toList();
  }

  // The plugins that an upload needs and this SDK lacks.
  static List<String> lacks(String entity) {
    return Stream.concat(Stream.of("session-parts"),
        list(PartsUploads.kindOf(entity).get("plugins")).stream().map(String::valueOf))
        .filter((name) -> !has(name)).toList();
  }

  Map<String, Object> facts() {
    return factsOf(this.entity);
  }

  Map<String, Object> kind() {
    return PartsUploads.kindOf(this.entity);
  }

  boolean is(String kind) {
    return Boolean.TRUE.equals(kind().get(kind));
  }

  private static Map<String, Object> model(String entity) {
    return mapOf(mapOf(BinaryTest.config(), "entity"), entity);
  }

  // Runs with other facts of the upload than those that the case began with.
  void restated(UnaryOperator<Map<String, Object>> facts, BinaryTest.Run run) throws Exception {
    Object held = model(this.entity).put("session", facts.apply(merged(facts())));
    try {
      run.run();
    }
    finally {
      model(this.entity).put("session", held);
    }
  }

  // Runs where a load of the upload itself hands out the link of each part, and the record
  // that opened the upload states one.
  void handingOut(BinaryTest.Run run) throws Exception {
    Map<String, Object> own = mapOf(facts(), "part");
    Object links = pointsOf(this.entity, own).get(0).get("links");
    Map<String, Object> told = new LinkedHashMap<>();
    PartsApi.linked(this.entity, told, links, this.far.far + "/parts/none");
    this.tells = map("open", told);
    Map<String, Object> itself = map("entity", null, "accessor", null, "args",
        Stream.concat(list(own.get("args")).stream(), Stream.of(keyOf(this.entity).name())).toList());
    Map<String, Object> args = new LinkedHashMap<>();
    mapOf(own, "fields").keySet().forEach((name) -> args.put(name, map("load", false)));
    List<Map<String, Object>> points = pointsOf(this.entity, map("op", "load"));
    List<Object> held = new ArrayList<>();
    points.forEach((point) -> held.add(point.put("links", links)));
    try {
      // The completion then lists each answer whole, but for its link.
      stating(this.entity, map("file", map("part", this.part), "session",
          map("part", itself, "complete", map("item", null)), "args", args), run);
    }
    finally {
      for (int i = 0; i < held.size(); i++) {
        points.get(i).put("links", held.get(i));
        points.get(i).values().removeIf((value) -> value == null);
      }
    }
  }

  // The usual answers from here on, and nothing has come yet. What the API has stays.
  PartsSite plan() {
    this.far.plan();
    this.parts.plan();
    this.signal = new CompletableFuture<>();
    return this;
  }

  // What the ends do with the nth request of a kind in place of the usual.
  PartsSite rule(String role, int nth, UnaryOperator<Answer> own) {
    this.parts.rule(role, nth, own);
    return this;
  }

  // From here on these requests of a kind are refused.
  PartsSite refusing(int status, String role, int... nths) {
    plan();
    for (int nth : nths) {
      rule(role, nth, (usual) -> LinkFar.say(status));
    }
    return this;
  }

  ProjectNameSDK client() {
    return client(Map.of(), Map.of(), Map.of());
  }

  // A client with its credential, but where a signer would refuse the parts: a form has no
  // hash of its bytes, nor has a body that is read as it goes.
  ProjectNameSDK client(Map<String, Object> binary, Map<String, Object> feature,
      Map<String, Object> options) {
    Map<String, Object> given = map("base", this.far.api, "path",
        map("prefix", "", "suffix", ""), "feature", features(binary, feature));
    if (!LinkTest.authed() || PartsUploads.bodyHashed()
        && ("form".equals(kind().get("bytes")) || options.containsKey("limit"))) {
      given.put("auth", map("active", false));
    }
    else {
      given.putAll(RunnerSupport.credential(CorpusWire.KEY, CorpusWire.SECRET));
      RunnerSupport.place(given, "auth.active", true);
    }
    given.putAll(options);
    return new ProjectNameSDK(RunnerSupport.filled(RunnerSupport.translated(given)));
  }

  // A project can start `retry`, so it is off where a case does not ask for it.
  private static Map<String, Object> features(Map<String, Object> binary,
      Map<String, Object> feature) {
    return merged(featured("retry") ? map("retry", map("active", false)) : Map.of(), feature,
        map("binary", merged(binary, map("active", true))));
  }

  // The entities beside its own that the file goes to, or is completed into.
  private List<String> beside() {
    return Stream.of("complete", "slot").map((role) -> mapOf(facts(), role).get("entity"))
        .filter((name) -> name != null).map(String::valueOf).distinct().toList();
  }

  // What names the record of each that an upload is for.
  Map<String, Object> naming(String id) {
    Map<String, Object> out = new LinkedHashMap<>();
    beside().forEach((name) -> out.put(name + "_id", id));
    return out;
  }

  // A client in test mode, with records for a file to go to.
  ProjectNameSDK offline(Map<String, Object> binary, String... ids) {
    Map<String, Object> held = new LinkedHashMap<>();
    for (String name : beside()) {
      Map<String, Object> records = new LinkedHashMap<>();
      for (String id : ids) {
        records.put(id, map(keyOf(name).field(), id));
      }
      held.put(name, records);
    }
    return ProjectNameSDK.testSDK(map("entity", held),
        RunnerSupport.atPath(map("feature", features(binary, Map.of()))));
  }

  Up fresh(ProjectNameSDK client) throws Exception {
    return fresh(client, this.entity);
  }

  static Up fresh(ProjectNameSDK client, String entity) throws Exception {
    return new Up((SdkEntity) PartsUploads.ACCESSOR.get(entity).invoke(client,
        new Object[] {null}));
  }

  Up opened(ProjectNameSDK client) throws Exception {
    return opened(client, Map.of());
  }

  // An entity whose upload is open, with the requests before it forgotten.
  Up opened(ProjectNameSDK client, Map<String, Object> more) throws Exception {
    plan();
    Up up = fresh(client);
    up.run("create", merged(this.opening, more));
    plan();
    return up;
  }

  // What a load of the upload takes beside its key.
  Map<String, Object> loadedBy() {
    Map<String, Object> out = merged(this.opening);
    out.keySet().retainAll(PartsUploads.argumentsFor(this.entity, "load"));
    return out;
  }

  // Another entity that loads the last upload, by what the endpoint takes.
  Up loaded(ProjectNameSDK client) throws Exception {
    Up up = fresh(client);
    up.run("load", merged(loadedBy(), map(keyOf(this.entity).name(), this.parts.last().id)));
    plan();
    return up;
  }

  // Opens an upload of every other entity that has one, under this key.
  void openOthers(ProjectNameSDK client, Object key) throws Exception {
    for (String name : uploads()) {
      if (!name.equals(this.entity)) {
        fresh(client, name).run("create", merged(
            openingOf(name, map("file", map("part", this.part))), map(keyOf(name).field(), key)));
      }
    }
  }

  // What a call of an operation of the upload is given where a program makes it by hand.
  Map<String, Object> byHand(Map<String, Object> op, Map<String, Object> record) {
    Map<String, Object> out = merged(BinaryTest.params(pointsOf(this.entity, op).get(0)),
        op.get("entity") == null ? record : Map.of());
    mapOf(op, "fields").forEach((name, path) -> {
      if (!((String) path).contains("{")) {
        out.put(name, PartsUploads.inside(record, (String) path));
      }
    });
    if (op.get("list") != null) {
      out.put((String) op.get("list"), List.of());
    }
    return out;
  }

  List<String> roles() {
    return this.parts.requests().stream().map((req) -> req.role).toList();
  }

  List<Req> took() {
    return this.far.took();
  }

  // The requests of so many parts of an upload, and of its completion.
  List<String> flow(int parts) {
    List<String> out = new ArrayList<>(Collections.nCopies(parts, "part"));
    if (is("complete")) {
      out.add("complete");
    }
    return out;
  }
}
