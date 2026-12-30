// The log feature over a list and an entity whose match is set, through a
// generated SDK in test mode. Each case prints one `log-probe:` line: the
// records listed, the calls to clean, the reads of a context's lazy maps, the
// hooks of what was logged, and those a feature added after log saw fire.
const LOG_RECORDS = 50

const LOG_CASES = ['off', 'warn', 'info', 'logger-refuses', 'logger-takes']

type LogCase = {
  listed: number, cleaned: number, maps?: number, logged: number, hooks: string, fired: string,
}

function logCases(out: string): Record<string, LogCase> {
  const found: Record<string, LogCase> = {}
  const line =
    /log-probe: ([a-z-]+) listed=(\d+) cleaned=(\d+)(?: maps=(\d+))? logged=(\d+) hooks=(\S*) fired=(\S*)/g
  for (const m of out.matchAll(line)) {
    found[m[1]] = {
      listed: Number(m[2]), cleaned: Number(m[3]), maps: null == m[4] ? undefined : Number(m[4]),
      logged: Number(m[5]), hooks: m[6], fired: m[7],
    }
  }
  return found
}

// A line the level leaves out costs no clean, and a line written is one per
// hook that fired, as a caller's logger with nothing to say is handed it.
function logFailures(out: string): string[] {
  const cases = logCases(out)
  const fails: string[] = []
  const missing = LOG_CASES.filter((name) => null == cases[name])
  if (0 < missing.length) return ['no log-probe line for ' + missing.join(', ')]

  for (const name of LOG_CASES) {
    if (LOG_RECORDS !== cases[name].listed) {
      fails.push(name + ': listed ' + cases[name].listed + ' of ' + LOG_RECORDS + ' records')
    }
  }
  const off = cases.off
  for (const name of ['warn', 'logger-refuses']) {
    const c = cases[name]
    if (0 !== c.logged) fails.push(name + ': ' + c.logged + ' line(s) written')
    if (off.cleaned !== c.cleaned) {
      fails.push(name + ': the log feature cleaned ' + (c.cleaned - off.cleaned) + ' record(s)')
    }
    if (off.maps !== c.maps) {
      fails.push(name + ': the log feature read a context\'s maps ' + c.maps + ' times, against ' + off.maps)
    }
  }
  for (const name of ['info', 'logger-takes']) {
    const c = cases[name]
    const fired = c.fired.split(',').filter((hook) => '' !== hook)
    if (fired.filter((hook) => 'PostConstructEntity' === hook).length < LOG_RECORDS) {
      fails.push(name + ': fewer than ' + LOG_RECORDS + ' entities were made: ' + c.fired)
    }
    if (!fired.includes('SetMatch')) fails.push(name + ': no match was set: ' + c.fired)
    if (c.hooks !== c.fired) fails.push(name + ': the lines are not one per hook fired: ' + c.hooks)
    if (c.cleaned <= off.cleaned) fails.push(name + ': the record written was not cleaned')
  }
  return fails
}

function logSummary(out: string): string {
  const cases = logCases(out)
  return LOG_CASES.filter((name) => null != cases[name])
    .map((name) => name + ': ' + cases[name].cleaned + ' cleaned, ' +
      (null == cases[name].maps ? '' : cases[name].maps + ' map reads, ') + cases[name].logged + ' logged')
    .join('; ')
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

const RECORDS = ${LOG_RECORDS}
const HOOKS = ['PostConstruct', 'PostConstructEntity', 'SetData', 'GetData', 'SetMatch', 'GetMatch',
  'PrePoint', 'PreSpec', 'PreRequest', 'PreResponse', 'PreResult']
const MAPS = ['out', 'data', 'reqdata', 'match', 'reqmatch', 'current']

const seed = {}
for (let i = 1; i <= RECORDS; i++) seed['c' + i] = { title: 'cat ' + i }

;(async () => {
  const kept = []
  const keep = (rec) => { kept.push(rec.hook) }
  const cases = {
    off: { active: false },
    warn: { active: true, level: 'warn' },
    info: { active: true, level: 'info' },
    'logger-refuses': { active: true, logger: { isLevelEnabled: () => false, info: keep } },
    'logger-takes': { active: true, logger: { info: keep } },
  }

  for (const [name, log] of Object.entries(cases)) {
    const lines = []
    const write = console.log
    console.log = (line) => { lines.push(String(line)) }
    let listed = []
    let cleaned = 0
    let maps = 0
    const fired = []
    const counted = []
    try {
      const client = SDK.test({ entity: { cat: seed } }, { feature: { log } })
      lines.length = 0
      kept.length = 0
      client._features.push(Object.fromEntries(HOOKS.map((hook) => [hook, () => { fired.push(hook) }])))
      const utility = client._rootctx.utility
      const clean = utility.clean
      utility.clean = (ctx, val) => { cleaned++; return clean(ctx, val) }
      const proto = Object.getPrototypeOf(client._rootctx)
      for (const map of MAPS) {
        const desc = Object.getOwnPropertyDescriptor(proto, map)
        if (null == desc || null == desc.get) continue
        counted.push([proto, map, desc])
        Object.defineProperty(proto, map, { ...desc, get() { maps++; return desc.get.call(this) } })
      }
      listed = await client.Cat().list()
      client.Cat().match({ id: 'c1' })
    }
    finally {
      console.log = write
      for (const [proto, map, desc] of counted) Object.defineProperty(proto, map, desc)
    }
    const hooks = [...lines.map((line) => JSON.parse(line).hook), ...kept]
    console.log('log-probe: ' + name + ' listed=' + listed.length + ' cleaned=' + cleaned +
      (0 < counted.length ? ' maps=' + maps : '') +
      ' logged=' + hooks.length + ' hooks=' + hooks.join(',') + ' fired=' + fired.join(','))
  }
})()
`


const GO_PROBE = String.raw`package sdktest

import (
	"context"
	"fmt"
	"io"
	"log/slog"
	"os"
	"regexp"
	"strings"
	"testing"

	sdk "GOMODULE"
)

const logProbeRecords = ${LOG_RECORDS}

const logProbeMark = "log-probe-mark"

type logProbeFeature struct {
	sdk.BaseFeature
	fired *[]string
}

func (f *logProbeFeature) fire(hook string) { *f.fired = append(*f.fired, hook) }

func (f *logProbeFeature) PostConstruct(*sdk.Context)       { f.fire("PostConstruct") }
func (f *logProbeFeature) PostConstructEntity(*sdk.Context) { f.fire("PostConstructEntity") }
func (f *logProbeFeature) SetData(*sdk.Context)             { f.fire("SetData") }
func (f *logProbeFeature) GetData(*sdk.Context)             { f.fire("GetData") }
func (f *logProbeFeature) SetMatch(*sdk.Context)            { f.fire("SetMatch") }
func (f *logProbeFeature) GetMatch(*sdk.Context)            { f.fire("GetMatch") }
func (f *logProbeFeature) PrePoint(*sdk.Context)            { f.fire("PrePoint") }
func (f *logProbeFeature) PreSpec(*sdk.Context)             { f.fire("PreSpec") }
func (f *logProbeFeature) PreRequest(*sdk.Context)          { f.fire("PreRequest") }
func (f *logProbeFeature) PreResponse(*sdk.Context)         { f.fire("PreResponse") }
func (f *logProbeFeature) PreResult(*sdk.Context)           { f.fire("PreResult") }

// A caller's handler, which answers every level with its enabled field.
type logProbeHandler struct {
	enabled bool
	kept    *[]string
}

func (h *logProbeHandler) Enabled(context.Context, slog.Level) bool { return h.enabled }

func (h *logProbeHandler) Handle(_ context.Context, r slog.Record) error {
	r.Attrs(func(a slog.Attr) bool {
		if "hook" == a.Key {
			*h.kept = append(*h.kept, a.Value.String())
		}
		return true
	})
	return nil
}

func (h *logProbeHandler) WithAttrs([]slog.Attr) slog.Handler { return h }
func (h *logProbeHandler) WithGroup(string) slog.Handler      { return h }

var logProbeLine = regexp.MustCompile("(?m)\\bname=log hook=(\\w+)")

// The built-in logger keeps the standard error it was made with, so the
// client is made while that is a pipe, and the list's lines follow the mark.
func logProbeList(seed, log map[string]any, kept *[]string) (int, int, []string, []string, error) {
	r, w, err := os.Pipe()
	if err != nil {
		return 0, 0, nil, nil, err
	}
	var buf strings.Builder
	read := make(chan struct{})
	go func() {
		_, _ = io.Copy(&buf, r)
		close(read)
	}()

	saved := os.Stderr
	os.Stderr = w
	client := sdk.TestSDK(map[string]any{"entity": map[string]any{"cat": seed}},
		map[string]any{"feature": map[string]any{"log": log}})
	os.Stderr = saved
	fmt.Fprintln(w, logProbeMark)
	*kept = (*kept)[:0]

	fired := []string{}
	client.Features = append(client.Features,
		&logProbeFeature{BaseFeature: *sdk.NewBaseFeature(), fired: &fired})
	utility := client.GetRootCtx().Utility
	clean := utility.Clean
	cleaned := 0
	utility.Clean = func(ctx *sdk.Context, val any) any {
		cleaned++
		return clean(ctx, val)
	}
	res, err := client.Cat(nil).List(nil, nil)
	client.Cat(nil).Match(map[string]any{"id": "c1"})
	utility.Clean = clean

	w.Close()
	<-read
	r.Close()

	_, after, _ := strings.Cut(buf.String(), logProbeMark+"\n")
	written := []string{}
	for _, m := range logProbeLine.FindAllStringSubmatch(after, -1) {
		written = append(written, m[1])
	}
	list, _ := res.([]any)
	return len(list), cleaned, written, fired, err
}

func TestLogProbe(t *testing.T) {
	seed := map[string]any{}
	for i := 1; i <= logProbeRecords; i++ {
		seed[fmt.Sprintf("c%d", i)] = map[string]any{"title": fmt.Sprintf("cat %d", i)}
	}
	kept := []string{}
	cases := []struct {
		name string
		log  map[string]any
	}{
		{"off", map[string]any{"active": false}},
		{"warn", map[string]any{"active": true, "level": "warn"}},
		{"info", map[string]any{"active": true, "level": "info"}},
		{"logger-refuses", map[string]any{"active": true,
			"logger": slog.New(&logProbeHandler{enabled: false, kept: &kept})}},
		{"logger-takes", map[string]any{"active": true,
			"logger": slog.New(&logProbeHandler{enabled: true, kept: &kept})}},
	}
	for _, c := range cases {
		listed, cleaned, written, fired, err := logProbeList(seed, c.log, &kept)
		if err != nil {
			t.Fatalf("%s: list failed: %v", c.name, err)
		}
		hooks := append(written, kept...)
		fmt.Printf("log-probe: %s listed=%d cleaned=%d logged=%d hooks=%s fired=%s\n",
			c.name, listed, cleaned, len(hooks), strings.Join(hooks, ","), strings.Join(fired, ","))
	}
}
`


// The JVM targets write through java.util.logging, so a handler keeps the hook
// of each line and a caller's logger refuses one by its own level. Each probe
// holds the SDK's logger, which java.util.logging references only weakly.
const JAVA_PROBE = String.raw`
import java.util.*;
import java.util.logging.*;
import voxgig.demosdk.core.*;
import voxgig.demosdk.feature.BaseFeature;

public class LogProbe {
  public static class Fired extends BaseFeature {
    final List<String> hooks = new ArrayList<>();
    @Override public void postConstruct(Context ctx) { hooks.add("PostConstruct"); }
    @Override public void postConstructEntity(Context ctx) { hooks.add("PostConstructEntity"); }
    @Override public void setData(Context ctx) { hooks.add("SetData"); }
    @Override public void getData(Context ctx) { hooks.add("GetData"); }
    @Override public void setMatch(Context ctx) { hooks.add("SetMatch"); }
    @Override public void getMatch(Context ctx) { hooks.add("GetMatch"); }
    @Override public void prePoint(Context ctx) { hooks.add("PrePoint"); }
    @Override public void preSpec(Context ctx) { hooks.add("PreSpec"); }
    @Override public void preRequest(Context ctx) { hooks.add("PreRequest"); }
    @Override public void preResponse(Context ctx) { hooks.add("PreResponse"); }
    @Override public void preResult(Context ctx) { hooks.add("PreResult"); }
  }

  static final List<String> kept = new ArrayList<>();
  static final Logger builtin = keeping(Logger.getLogger("DemoSDK.log"));

  static Logger keeping(Logger logger) {
    logger.setUseParentHandlers(false);
    logger.addHandler(new Handler() {
      @Override public void publish(LogRecord record) {
        kept.add(record.getMessage().replaceFirst("hook=(\\w+).*", "$1"));
      }
      @Override public void flush() { }
      @Override public void close() { }
    });
    return logger;
  }

  static Logger supplied(Level level) {
    Logger logger = keeping(Logger.getAnonymousLogger());
    logger.setLevel(level);
    return logger;
  }

  static Map<String, Object> m(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < kv.length; i += 2) out.put((String) kv[i], kv[i + 1]);
    return out;
  }

  public static void main(String[] args) {
    Map<String, Object> seed = m();
    for (int i = 1; i <= ${LOG_RECORDS}; i++) seed.put("c" + i, m("title", "cat " + i));

    Object[][] cases = {
      { "off", m("active", false) },
      { "warn", m("active", true, "level", "warn") },
      { "info", m("active", true, "level", "info") },
      { "logger-refuses", m("active", true, "logger", supplied(Level.WARNING)) },
      { "logger-takes", m("active", true, "logger", supplied(Level.INFO)) },
    };
    for (Object[] c : cases) {
      DemoSDK sdk = DemoSDK.testSDK(m("entity", m("cat", seed)), m("feature", m("log", c[1])));
      kept.clear();
      Fired fired = new Fired();
      sdk.features.add(fired);
      int[] cleaned = { 0 };
      Utility utility = sdk.getRootCtx().utility;
      Utility.CleanFn clean = utility.clean;
      utility.clean = (ctx, val) -> { cleaned[0]++; return clean.apply(ctx, val); };
      int listed = ((List<?>) sdk.cat(null).list(null, null)).size();
      sdk.cat(null).match(m("id", "c1"));
      System.out.println("log-probe: " + c[0] + " listed=" + listed + " cleaned=" + cleaned[0] +
        " logged=" + kept.size() + " hooks=" + String.join(",", kept) +
        " fired=" + String.join(",", fired.hooks));
    }
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import java.util.logging.Handler
import java.util.logging.Level
import java.util.logging.LogRecord
import java.util.logging.Logger
import org.junit.jupiter.api.Test

import voxgig.demosdk.core.Context
import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.feature.BaseFeature

class LogProbeFired : BaseFeature() {
  val hooks = mutableListOf<String>()
  override fun postConstruct(ctx: Context) { hooks.add("PostConstruct") }
  override fun postConstructEntity(ctx: Context) { hooks.add("PostConstructEntity") }
  override fun setData(ctx: Context) { hooks.add("SetData") }
  override fun getData(ctx: Context) { hooks.add("GetData") }
  override fun setMatch(ctx: Context) { hooks.add("SetMatch") }
  override fun getMatch(ctx: Context) { hooks.add("GetMatch") }
  override fun prePoint(ctx: Context) { hooks.add("PrePoint") }
  override fun preSpec(ctx: Context) { hooks.add("PreSpec") }
  override fun preRequest(ctx: Context) { hooks.add("PreRequest") }
  override fun preResponse(ctx: Context) { hooks.add("PreResponse") }
  override fun preResult(ctx: Context) { hooks.add("PreResult") }
}

class LogProbe {
  private val kept = mutableListOf<String>()
  private val builtin = keeping(Logger.getLogger("DemoSDK.log"))

  private fun keeping(logger: Logger): Logger {
    logger.useParentHandlers = false
    logger.addHandler(object : Handler() {
      override fun publish(record: LogRecord) {
        kept.add(record.message.substringAfter("hook=").substringBefore(" "))
      }
      override fun flush() {}
      override fun close() {}
    })
    return logger
  }

  private fun supplied(level: Level): Logger {
    val logger = keeping(Logger.getAnonymousLogger())
    logger.level = level
    return logger
  }

  private fun m(vararg kv: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (i in kv.indices step 2) out[kv[i] as String] = kv[i + 1]
    return out
  }

  @Test
  fun logProbe() {
    val seed = m()
    for (i in 1..${LOG_RECORDS}) seed["c" + i] = m("title", "cat " + i)

    val cases = listOf(
      "off" to m("active", false),
      "warn" to m("active", true, "level", "warn"),
      "info" to m("active", true, "level", "info"),
      "logger-refuses" to m("active", true, "logger", supplied(Level.WARNING)),
      "logger-takes" to m("active", true, "logger", supplied(Level.INFO)),
    )
    for ((name, log) in cases) {
      val sdk = DemoSDK.testSDK(m("entity", m("cat", seed)), m("feature", m("log", log)))
      kept.clear()
      val fired = LogProbeFired()
      sdk.features.add(fired)
      var cleaned = 0
      val utility = sdk.getRootCtx().utility!!
      val clean = utility.clean
      utility.clean = { ctx, value -> cleaned++; clean(ctx, value) }
      val listed = (sdk.cat(null).list(null, null) as List<*>).size
      sdk.cat(null).match(m("id", "c1"))
      println("log-probe: " + name + " listed=" + listed + " cleaned=" + cleaned +
        " logged=" + kept.size + " hooks=" + kept.joinToString(",") +
        " fired=" + fired.hooks.joinToString(","))
    }
  }
}
`


const SCALA_PROBE = String.raw`
import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.logging.{Handler, Level, LogRecord, Logger}
import voxgig.demosdk.core.{Context, DemoSDK}
import voxgig.demosdk.feature.BaseFeature

object LogProbeMain {
  private class Fired extends BaseFeature {
    val hooks = new ArrayList[String]()
    override def postConstruct(ctx: Context): Unit = hooks.add("PostConstruct")
    override def postConstructEntity(ctx: Context): Unit = hooks.add("PostConstructEntity")
    override def setData(ctx: Context): Unit = hooks.add("SetData")
    override def getData(ctx: Context): Unit = hooks.add("GetData")
    override def setMatch(ctx: Context): Unit = hooks.add("SetMatch")
    override def getMatch(ctx: Context): Unit = hooks.add("GetMatch")
    override def prePoint(ctx: Context): Unit = hooks.add("PrePoint")
    override def preSpec(ctx: Context): Unit = hooks.add("PreSpec")
    override def preRequest(ctx: Context): Unit = hooks.add("PreRequest")
    override def preResponse(ctx: Context): Unit = hooks.add("PreResponse")
    override def preResult(ctx: Context): Unit = hooks.add("PreResult")
  }

  private val kept = new ArrayList[String]()
  // Held for the run: the log manager holds a named logger only weakly, and
  // Scala makes no field of a private value that nothing reads.
  val builtin = keeping(Logger.getLogger("DemoSDK.log"))

  private def keeping(logger: Logger): Logger = {
    logger.setUseParentHandlers(false)
    logger.addHandler(new Handler {
      override def publish(record: LogRecord): Unit =
        kept.add(record.getMessage.stripPrefix("hook=").takeWhile(_ != ' '))
      override def flush(): Unit = ()
      override def close(): Unit = ()
    })
    logger
  }

  private def supplied(level: Level): Logger = {
    val logger = keeping(Logger.getAnonymousLogger())
    logger.setLevel(level)
    logger
  }

  private def m(kv: Object*): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    kv.grouped(2).foreach(p => out.put(p(0).asInstanceOf[String], p(1)))
    out
  }

  def main(args: Array[String]): Unit = {
    val yes = java.lang.Boolean.TRUE
    val seed = m()
    for (i <- 1 to ${LOG_RECORDS}) seed.put("c" + i, m("title", "cat " + i))

    for ((name, log) <- Seq(
      "off" -> m("active", java.lang.Boolean.FALSE),
      "warn" -> m("active", yes, "level", "warn"),
      "info" -> m("active", yes, "level", "info"),
      "logger-refuses" -> m("active", yes, "logger", supplied(Level.WARNING)),
      "logger-takes" -> m("active", yes, "logger", supplied(Level.INFO)))) {
      val sdk = DemoSDK.testSDK(m("entity", m("cat", seed)), m("feature", m("log", log)))
      kept.clear()
      val fired = new Fired
      sdk.features.add(fired)
      var cleaned = 0
      val utility = sdk.getRootCtx().utility
      val clean = utility.clean
      utility.clean = (ctx, value) => { cleaned += 1; clean(ctx, value) }
      val listed = sdk.cat(null).list(null, null).asInstanceOf[JList[?]].size
      sdk.cat(null).matchArgs(m("id", "c1"))
      println("log-probe: " + name + " listed=" + listed + " cleaned=" + cleaned +
        " logged=" + kept.size + " hooks=" + String.join(",", kept) +
        " fired=" + String.join(",", fired.hooks))
    }
  }
}
`


const LOG_PROBES: Record<string, string> = {
  node: NODE_PROBE,
  go: GO_PROBE,
  java: JAVA_PROBE,
  kotlin: KOTLIN_PROBE,
  scala: SCALA_PROBE,
}


export {
  LOG_CASES,
  LOG_PROBES,
  LOG_RECORDS,
  logCases,
  logFailures,
  logSummary,
}
