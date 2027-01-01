package JAVAPACKAGE.sdktest;

// What the runners of the binary feature's shared cases have in common. A case is a
// conversation: calls, and for each the requests that it sends, with their answers.
// What one kind of case says for itself is abstract.

import static JAVAPACKAGE.sdktest.CorpusCase.count;
import static JAVAPACKAGE.sdktest.CorpusCase.differs;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusCase.misses;
import static JAVAPACKAGE.sdktest.CorpusCase.text;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.fail;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.function.BiFunction;
import java.util.function.Function;
import java.util.logging.Handler;
import java.util.logging.Level;
import java.util.logging.LogRecord;
import java.util.logging.Logger;

import org.junit.jupiter.api.Assumptions;

import JAVAPACKAGE.core.Feature;
import JAVAPACKAGE.core.OptionEntry;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.Option;

@SuppressWarnings({"unchecked"})
abstract class CorpusSupport extends CorpusWire {

  private static final ExecutorService CALLS = Executors.newCachedThreadPool((run) -> {
    Thread thread = new Thread(run, "corpus");
    thread.setDaemon(true);
    return thread;
  });

  static boolean featured(String name) {
    return BinaryTest.mapOf(BinaryTest.config(), "feature").containsKey(name);
  }

  ProjectNameSDK client;
  SdkEntity ent;
  Map<String, Object> last;
  // A client of this case holds no credential.
  boolean open = false;

  CorpusSupport(Map<String, Object> kase) {
    super(kase);
  }

  // The entity that a new client's calls are made on, and what a mock holds in test mode.
  abstract void begin() throws Exception;

  abstract Map<String, Object> mocked(Map<String, Object> options);

  // Makes a step's call. The token that this leaves, and how its outcome differs.
  abstract Object call(Map<String, Object> step, Map<String, Object> ctrl) throws Exception;

  abstract Map<String, Object> token() throws Exception;

  abstract List<String> outcome(Map<String, Object> out, Object got, Map<String, Object> token)
      throws Exception;

  private void openClient(Map<String, Object> how) throws Exception {
    Function<String, Object> stated = (name) -> how.get(name) != null ? how.get(name)
        : this.kase.get(name);
    Map<String, Object> features = new LinkedHashMap<>();
    for (Object given : list(stated.apply("feature"))) {
      Map<String, Object> one = (Map<String, Object>) given;
      String name = String.valueOf(one.get("name"));
      features.put(name, "test".equals(name) ? mocked(one) : one);
    }
    if (featured("log")) {
      features.put("log", map("name", "log", "active", true, "logger", logger()));
    }
    // What the project starts for every client would add to the requests of a case.
    for (String name : BinaryTest.mapOf(BinaryTest.config(), "feature").keySet()) {
      if (RunnerSupport.turnedOn(Map.of(), name)) {
        features.putIfAbsent(name, map("name", name, "active", false));
      }
    }
    BiFunction<String, Map<String, Object>, Object> fetch = this::answer;
    Map<String, Object> options = map("base", member(this.kase.get("origin"), "api"),
        "path", map("prefix", "", "suffix", ""), "system", map("fetch", fetch),
        "headers", map("x-canary", CANARY, "cookie", "sid=" + COOKIE));
    if (!this.open && RunnerSupport.atHome(BinaryTest.mapOf(BinaryTest.config(), "options"))
        .get("auth") != null) {
      options.putAll(RunnerSupport.credential(KEY, SECRET));
      RunnerSupport.place(options, "auth.active", true);
    }
    options.putAll(merged(stated.apply("options")));
    options.put("feature", new ArrayList<>(features.values()));
    this.client = new ProjectNameSDK(RunnerSupport.filled(RunnerSupport.translated(options)));
    begin();
  }

  private Logger logger() {
    Logger logger = Logger.getAnonymousLogger();
    logger.setUseParentHandlers(false);
    logger.setLevel(Level.ALL);
    logger.addHandler(new Handler() {
      @Override
      public void publish(LogRecord line) {
        CorpusSupport.this.lines.append(line.getMessage()).append('\n');
      }

      @Override
      public void flush() {}

      @Override
      public void close() {}
    });
    return logger;
  }

  private void runStep(Map<String, Object> step) throws Exception {
    synchronized (this) {
      this.step++;
      this.request = 0;
      wire(list(step.get("wire")));
    }
    if (this.client == null || step.get("client") != null) {
      openClient(BinaryTest.mapOf(step, "client"));
    }
    Map<String, Object> explain = new LinkedHashMap<>();
    Map<String, Object> ctrl = merged(map("explain", explain), step.get("ctrl"));
    long began = System.nanoTime();
    Object got = null;
    Throwable err = null;
    Future<Object> running = CALLS.submit(() -> call(step, ctrl));
    try {
      got = running.get(20, TimeUnit.SECONDS);
    }
    catch (ExecutionException failure) {
      err = failure.getCause();
    }
    long took = (System.nanoTime() - began) / 1_000_000;

    Map<String, Object> out = BinaryTest.mapOf(step, "out");
    Map<String, Object> want = BinaryTest.mapOf(out, "err");
    Map<String, Object> token = token();
    this.last = token == null ? this.last : token;
    if (!wire().isEmpty()) {
      note("wire", List.of(wire().size() + " more were to follow"));
    }
    if (took < count(out.get("took"))) {
      note("out", List.of("it took no more than " + took + " ms"));
    }
    if (out.get("err") != null && err == null) {
      note("out", List.of("the call was to fail"));
    }
    if (out.get("err") == null && err != null) {
      note("out", List.of("the call failed: " + CorpusCase.quoted(err)));
    }
    for (String name : List.of("code", "status")) {
      note("out", differs(err instanceof SdkError ? member(err, name) : null,
          want.getOrDefault(name, CorpusCase.UNSAID), "the error." + name));
    }
    String message = err == null ? "" : String.valueOf(err.getMessage());
    note("out", misses(message, want.get("has"), want.get("lacks"), "the message " + message));
    for (Map.Entry<String, Object> kept : BinaryTest.mapOf(out, "kept").entrySet()) {
      note("out", differs(feature(kept.getKey()), kept.getValue(), kept.getKey()));
    }
    note("out", outcome(out, got, token));

    // A token's own URL is all that shows a link.
    List<Object> lacks = new ArrayList<>(OWN);
    lacks.add(STEM);
    lacks.addAll(list(this.kase.get("secret")));
    Map<String, Object> shown = map("error", err == null ? "" : CorpusCase.quoted(err),
        "explain", text(explain), "log", this.lines.toString(),
        "token", text(merged(token, map("url", ""))));
    this.client.features.forEach((one) -> shown.put("feature " + one.getName(), text(one)));
    shown.forEach((name, text) -> note("secret", misses((String) text, null, lacks,
        "its " + name)));
  }

  private Feature feature(String name) {
    return this.client.features.stream().filter((one) -> name.equals(one.getName()))
        .findFirst().orElse(null);
  }

  // Runs the steps of a case. What is wrong with it: a control must have a finding of
  // its own, and no other case has any.
  List<String> runSteps() {
    try {
      for (Object step : list(this.kase.get("steps"))) {
        runStep((Map<String, Object>) step);
      }
    }
    catch (Exception | AssertionError err) {
      return List.of("threw: " + CorpusCase.quoted(err));
    }
    Object control = this.kase.get("control");
    List<String> other;
    synchronized (this) {
      other = this.found.stream().filter((what) -> !what.startsWith(control + ": ")).toList();
      return control == null || other.size() < this.found.size() ? other
          : List.of("the check that it is a control of found nothing");
    }
  }

  // The first plugin, feature or option of a case that this SDK does not have.
  static String lacksOf(Map<String, Object> kase, List<String> plugins) {
    List<Object> asked = new ArrayList<>(plugins);
    asked.addAll(list(kase.get("plugin")));
    for (Object plugin : asked) {
      if (!BinaryTest.has(String.valueOf(plugin))) {
        return String.valueOf(plugin);
      }
    }
    List<Map<String, Object>> clients = new ArrayList<>(List.of(kase));
    list(kase.get("steps")).forEach((step) -> clients.add(BinaryTest.mapOf(step, "client")));
    for (Map<String, Object> client : clients) {
      for (Object feature : list(client.get("feature"))) {
        if (!featured(String.valueOf(member(feature, "name")))) {
          return String.valueOf(member(feature, "name"));
        }
      }
      for (String id : BinaryTest.mapOf(client, "options").keySet()) {
        OptionEntry entry = Option.OPTION.get(id);
        if (entry != null && entry.retired() != null) {
          return id;
        }
      }
    }
    return null;
  }

  // Runs each case of a section that this SDK can drive, and says how many that were.
  static void runSection(String name, Function<Map<String, Object>, String> missing,
      Function<Map<String, Object>, List<String>> runCase) {
    String section = "feature.binary." + name;
    Map<String, Object> held = BinaryTest.mapOf(BinaryTest.mapOf(BinaryTest.mapOf(
        RunnerSupport.loadTestSpec(), "feature"), "binary"), name);
    if (held.isEmpty()) {
      System.out.println(section + ": no such section in this project's corpus");
      Assumptions.abort(section + ": no such section in this project's corpus");
    }
    List<Object> cases = list(held.get("set"));
    assertFalse(cases.isEmpty(), "corpus section " + section + " holds ZERO cases");

    List<String> failed = new ArrayList<>();
    int ran = 0;
    for (Object one : cases) {
      Map<String, Object> kase = (Map<String, Object>) one;
      String lacking = missing.apply(kase);
      if (lacking != null) {
        System.out.println("skip \"" + kase.get("name") + "\": needs " + lacking
            + ", which this SDK does not have");
        continue;
      }
      ran++;
      runCase.apply(kase).forEach((what) -> failed.add(kase.get("name") + ": " + what));
    }
    System.out.println(section + ": ran " + ran + " of " + cases.size() + " case(s)");
    if (!failed.isEmpty()) {
      fail(section + ": " + failed.size() + " finding(s)\n" + String.join("\n", failed));
    }
    Assumptions.assumeTrue(0 < ran, section + ": inert (this SDK can drive none of its cases)");
  }
}
