// The log feature's level, through a generated SDK in test mode. A case is a
// load by a client with its level set, its lines between the case's marks on
// the stream the built-in logger writes to. Every hook writes at info.
// [case, the client's level, the level of a second client made after it]
const LEVEL_CASES: [string, string | null, string | null][] = [
  ['unset', null, null],
  ['trace', 'trace', null],
  ['debug', 'debug', null],
  ['info', 'info', null],
  ['warn', 'warn', null],
  ['error', 'error', null],
  ['fatal', 'fatal', null],
  ['silent', 'silent', null],
  ['unknown', 'verbose', null],
  ['apart', 'info', 'silent'],
]

const LEVEL_SILENT = ['warn', 'error', 'fatal', 'silent']

// ts and js refuse a level no logger has; every other target reads it as info.
const LEVEL_REFUSES = ['ts', 'js']

// Their probe hands the logger a stream that keeps each piece it is given: a
// line in several pieces mixes with those of calls on other threads.
const LEVEL_PIECES = ['cpp', 'clojure']

// Each fires once in a load, whatever else a target's entity fires.
const LEVEL_STAGES = ['PrePoint', 'PreSpec', 'PreRequest', 'PreResponse', 'PreResult']

type LevelOut = {
  // The hooks of the lines written, by case.
  lines: Record<string, string[]>
  refused: string[]
  // The records a caller's logger took from a client whose level is silent.
  supplied: number | null
  // Of the pieces a stream was given, those that are one whole line.
  whole: [number, number] | null
}

function levelOutcomes(out: string): LevelOut {
  const found: LevelOut = { lines: {}, refused: [], supplied: null, whole: null }
  let current: string | null = null
  for (const line of out.split('\n')) {
    const whole = /level-probe: whole (\d+) of (\d+)/.exec(line)
    if (null != whole) found.whole = [Number(whole[1]), Number(whole[2])]
    const mark = /level-probe: (begin|end|refused|supplied) (\w+)/.exec(line)
    if (null != mark) {
      if ('begin' === mark[1]) found.lines[current = mark[2]] = []
      if ('end' === mark[1]) current = null
      if ('refused' === mark[1]) found.refused.push(mark[2])
      if ('supplied' === mark[1]) found.supplied = Number(mark[2])
      continue
    }
    const hook = /\bhook["=: ]+((?:Pre|Post|Set|Get)[A-Z]\w+)/.exec(line)
    if (null != current && null != hook) found.lines[current].push(hook[1])
  }
  return found
}

function levelFailures(target: string, out: string): string[] {
  const found = levelOutcomes(out)
  const refused = LEVEL_REFUSES.includes(target) ? ['unknown'] : []
  const fails: string[] = []
  if (found.refused.join() !== refused.join()) {
    fails.push('refused [' + found.refused.join() + '], not [' + refused.join() + ']')
  }
  for (const [name] of LEVEL_CASES.filter((c) => !refused.includes(c[0]))) {
    const lines = found.lines[name]
    if (null == lines) {
      fails.push(name + ': the case did not run')
      continue
    }
    const stages = lines.filter((hook) => LEVEL_STAGES.includes(hook))
    const want = LEVEL_SILENT.includes(name) ? [] : LEVEL_STAGES
    if (stages.join() !== want.join() || (0 === want.length && 0 < lines.length)) {
      fails.push(name + ': ' + lines.length + ' line(s) written, ' +
        (0 === want.length ? 'not none' : 'not one per stage') + ': ' + lines.join())
    }
  }
  if ((found.supplied ?? 0) < LEVEL_STAGES.length) {
    fails.push('a caller\'s logger took ' + found.supplied + ' record(s) from a silent client')
  }
  if (LEVEL_PIECES.includes(target)) {
    const [whole, pieces] = found.whole ?? [0, 0]
    if (pieces < LEVEL_STAGES.length || whole !== pieces) {
      fails.push(whole + ' of the ' + pieces + ' piece(s) written are a whole line')
    }
  }
  return fails
}

// The lines each case wrote, for the lane to report.
function levelSummary(out: string): string {
  const found = levelOutcomes(out)
  return LEVEL_CASES.map(([name]) => name + ' ' +
    (found.refused.includes(name) ? 'refused' : found.lines[name]?.length ?? 'not run'))
    .concat('supplied ' + found.supplied)
    .concat(null == found.whole ? [] : ['whole ' + found.whole.join(' of ')]).join(', ')
}


// The cases as literals in a probe's own language.
const cases = (nil: string, open: string, close: string, sep = ', '): string =>
  LEVEL_CASES.map((c) => open +
    c.map((v) => null == v ? nil : JSON.stringify(v)).join(', ') + close).join(sep)


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

const client = (log) => SDK.test({ entity: { cat: { c1: { title: 'one' } } } },
  { feature: { log: { active: true, ...log } } })
const leveled = (level) => client(null == level ? {} : { level })

;(async () => {
  for (const [name, level, other] of [${cases('null', '[', ']')}]) {
    console.log('level-probe: begin ' + name)
    try {
      const sdk = leveled(level)
      if (null != other) leveled(other)
      await sdk.Cat().load({ id: 'c1' })
    }
    catch (e) {
      console.log('level-probe: ' + (/unknown level: verbose/.test(e.message) ? 'refused ' : 'failed ') + name)
    }
    console.log('level-probe: end ' + name)
  }

  let taken = 0
  await client({ level: 'silent', logger: { info: () => { taken++ } } }).Cat().load({ id: 'c1' })
  console.log('level-probe: supplied ' + taken)
})()
`


const GO_PROBE = String.raw`package sdktest

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"testing"

	sdk "GOMODULE"
)

type levelProbeHandler struct{ taken *int }

func (h *levelProbeHandler) Enabled(context.Context, slog.Level) bool { return true }
func (h *levelProbeHandler) Handle(context.Context, slog.Record) error {
	*h.taken++
	return nil
}
func (h *levelProbeHandler) WithAttrs([]slog.Attr) slog.Handler { return h }
func (h *levelProbeHandler) WithGroup(string) slog.Handler      { return h }

func levelProbeClient(level string, logger *slog.Logger) *sdk.DemoSDK {
	log := map[string]any{"active": true}
	if "" != level {
		log["level"] = level
	}
	if nil != logger {
		log["logger"] = logger
	}
	return sdk.TestSDK(
		map[string]any{"entity": map[string]any{"cat": map[string]any{"c1": map[string]any{"title": "one"}}}},
		map[string]any{"feature": map[string]any{"log": log}})
}

func levelProbeLoad(t *testing.T, client *sdk.DemoSDK) {
	if _, err := client.Cat(nil).Load(map[string]any{"id": "c1"}, nil); err != nil {
		t.Fatalf("load failed: %v", err)
	}
}

func TestLevelProbe(t *testing.T) {
	for _, c := range [][3]string{${cases('""', '{', '}')}} {
		fmt.Fprintln(os.Stderr, "level-probe: begin "+c[0])
		client := levelProbeClient(c[1], nil)
		if "" != c[2] {
			levelProbeClient(c[2], nil)
		}
		levelProbeLoad(t, client)
		fmt.Fprintln(os.Stderr, "level-probe: end "+c[0])
	}

	taken := 0
	levelProbeLoad(t, levelProbeClient("silent", slog.New(&levelProbeHandler{taken: &taken})))
	fmt.Fprintln(os.Stderr, "level-probe: supplied", taken)
}
`


const PY_PROBE = String.raw`
import sys

from demo_sdk import DemoSDK


def client(**log):
    return DemoSDK.test({"entity": {"cat": {"c1": {"title": "one"}}}}, {"feature": {"log": {"active": True, **log}}})


def leveled(level):
    return client() if level is None else client(level=level)


def mark(text):
    sys.stderr.write("level-probe: " + text + "\n")


for name, level, other in [${cases('None', '(', ')')}]:
    mark("begin " + name)
    sdk = leveled(level)
    if other is not None:
        leveled(other)
    sdk.Cat(None).load({"id": "c1"}, None)
    mark("end " + name)

taken = []
client(level="silent", logger={"info": taken.append}).Cat(None).load({"id": "c1"}, None)
mark("supplied %d" % len(taken))
`


const RB_PROBE = String.raw`
require 'stringio'
require_relative 'Demo_sdk'

def client(log)
  DemoSDK.test({ 'entity' => { 'cat' => { 'c1' => { 'title' => 'one' } } } },
               { 'feature' => { 'log' => { 'active' => true }.merge(log) } })
end

def leveled(level)
  client(level.nil? ? {} : { 'level' => level })
end

[${cases('nil', '[', ']')}].each do |name, level, other|
  $stderr.puts "level-probe: begin #{name}"
  sdk = leveled(level)
  leveled(other) unless other.nil?
  sdk.Cat(nil).load({ 'id' => 'c1' }, nil)
  $stderr.puts "level-probe: end #{name}"
end

sink = StringIO.new
client({ 'level' => 'silent', 'logger' => sink }).Cat(nil).load({ 'id' => 'c1' }, nil)
$stderr.puts "level-probe: supplied #{sink.string.lines.length}"
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

$client = fn (array $log) => DemoSDK::test(['entity' => ['cat' => ['c1' => ['title' => 'one']]]],
    ['feature' => ['log' => array_merge(['active' => true], $log)]]);
$leveled = fn (?string $level) => $client(null === $level ? [] : ['level' => $level]);

foreach ([${cases('null', '[', ']')}] as [$name, $level, $other]) {
    fwrite(STDERR, 'level-probe: begin ' . $name . "\n");
    $sdk = $leveled($level);
    if (null !== $other) {
        $leveled($other);
    }
    $sdk->Cat(null)->load(['id' => 'c1'], null);
    fwrite(STDERR, 'level-probe: end ' . $name . "\n");
}

$taken = 0;
$client(['level' => 'silent', 'logger' => function ($line) use (&$taken) { $taken++; }])
    ->Cat(null)->load(['id' => 'c1'], null);
fwrite(STDERR, 'level-probe: supplied ' . $taken . "\n");
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use DemoSDK;

sub client {
  return DemoSDK->test({ entity => { cat => { c1 => { title => 'one' } } } },
    { feature => { log => { active => 1, @_ } } });
}

sub leveled { return defined $_[0] ? client(level => $_[0]) : client() }

for my $c (${cases('undef', '[', ']')}) {
  my ($name, $level, $other) = @$c;
  print STDERR "level-probe: begin $name\n";
  my $sdk = leveled($level);
  leveled($other) if defined $other;
  $sdk->Cat(undef)->load({ id => 'c1' }, undef);
  print STDERR "level-probe: end $name\n";
}

my $taken = 0;
client(level => 'silent', logger => sub { $taken++ })->Cat(undef)->load({ id => 'c1' }, undef);
print STDERR "level-probe: supplied $taken\n";
`


const LUA_PROBE = String.raw`
local sdk = require("demo_sdk")

local function client(log)
  log.active = true
  return sdk.test({ entity = { cat = { c1 = { title = "one" } } } }, { feature = { log = log } })
end

local function mark(text) io.stderr:write("level-probe: " .. text .. "\n") end

local cases = { ${cases('false', '{ ', ' }')} }
for _, c in ipairs(cases) do
  mark("begin " .. c[1])
  local cl = client({ level = c[2] or nil })
  if c[3] then client({ level = c[3] }) end
  local _, err = cl:Cat(nil):load({ id = "c1" }, nil)
  assert(err == nil, tostring(err))
  mark("end " .. c[1])
end

local taken = 0
client({ level = "silent", logger = { info = function() taken = taken + 1 end } }):Cat(nil):load({ id = "c1" }, nil)
mark("supplied " .. taken)
`


const JAVA_PROBE = String.raw`
import java.util.*;
import java.util.logging.*;
import voxgig.demosdk.core.*;

public class LevelProbe {
  static Map<String, Object> m(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < kv.length; i += 2) out.put((String) kv[i], kv[i + 1]);
    return out;
  }

  static DemoSDK client(String level, Logger logger) {
    Map<String, Object> log = m("active", true);
    if (level != null) log.put("level", level);
    if (logger != null) log.put("logger", logger);
    return DemoSDK.testSDK(m("entity", m("cat", m("c1", m("title", "one")))), m("feature", m("log", log)));
  }

  public static void main(String[] args) {
    String[][] cases = { ${cases('null', '{ ', ' }')} };
    for (String[] c : cases) {
      System.err.println("level-probe: begin " + c[0]);
      DemoSDK sdk = client(c[1], null);
      if (c[2] != null) client(c[2], null);
      sdk.cat(null).load(m("id", "c1"), null);
      System.err.println("level-probe: end " + c[0]);
    }

    int[] taken = { 0 };
    Logger logger = Logger.getAnonymousLogger();
    logger.setUseParentHandlers(false);
    logger.addHandler(new Handler() {
      @Override public void publish(LogRecord record) { taken[0]++; }
      @Override public void flush() { }
      @Override public void close() { }
    });
    client("silent", logger).cat(null).load(m("id", "c1"), null);
    System.err.println("level-probe: supplied " + taken[0]);
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import java.util.logging.Handler
import java.util.logging.LogRecord
import java.util.logging.Logger
import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK

class LevelProbe {
  private fun m(vararg kv: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (i in kv.indices step 2) out[kv[i] as String] = kv[i + 1]
    return out
  }

  private fun client(level: String?, logger: Logger?): DemoSDK {
    val log = m("active", true)
    if (level != null) log["level"] = level
    if (logger != null) log["logger"] = logger
    return DemoSDK.testSDK(m("entity", m("cat", m("c1", m("title", "one")))), m("feature", m("log", log)))
  }

  @Test
  fun levelProbe() {
    for ((name, level, other) in listOf(${cases('null', 'Triple<String, String?, String?>(', ')')})) {
      System.err.println("level-probe: begin " + name)
      val sdk = client(level, null)
      if (other != null) client(other, null)
      sdk.cat(null).load(m("id", "c1"), null)
      System.err.println("level-probe: end " + name)
    }

    var taken = 0
    val logger = Logger.getAnonymousLogger()
    logger.useParentHandlers = false
    logger.addHandler(object : Handler() {
      override fun publish(record: LogRecord) { taken++ }
      override fun flush() {}
      override fun close() {}
    })
    client("silent", logger).cat(null).load(m("id", "c1"), null)
    System.err.println("level-probe: supplied " + taken)
  }
}
`


const SCALA_PROBE = String.raw`
import java.util.{LinkedHashMap, Map => JMap}
import java.util.logging.{Handler, LogRecord, Logger}
import voxgig.demosdk.core.DemoSDK

object LevelProbeMain {
  private def m(kv: Object*): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    kv.grouped(2).foreach(p => out.put(p(0).asInstanceOf[String], p(1)))
    out
  }

  private def client(level: String, logger: Logger): DemoSDK = {
    val log = m("active", java.lang.Boolean.TRUE)
    if (level != null) log.put("level", level)
    if (logger != null) log.put("logger", logger)
    DemoSDK.testSDK(m("entity", m("cat", m("c1", m("title", "one")))), m("feature", m("log", log)))
  }

  def main(args: Array[String]): Unit = {
    for ((name, level, other) <- Seq[(String, String, String)](${cases('null', '(', ')')})) {
      System.err.println("level-probe: begin " + name)
      val sdk = client(level, null)
      if (other != null) client(other, null)
      sdk.cat(null).load(m("id", "c1"), null)
      System.err.println("level-probe: end " + name)
    }

    var taken = 0
    val logger = Logger.getAnonymousLogger()
    logger.setUseParentHandlers(false)
    logger.addHandler(new Handler {
      override def publish(record: LogRecord): Unit = taken += 1
      override def flush(): Unit = ()
      override def close(): Unit = ()
    })
    client("silent", logger).cat(null).load(m("id", "c1"), null)
    System.err.println("level-probe: supplied " + taken)
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;

public static class LevelProbe
{
    static Dictionary<string, object?> M(params object?[] kv)
    {
        var outm = new Dictionary<string, object?>();
        for (var i = 0; i < kv.Length; i += 2) outm[(string)kv[i]!] = kv[i + 1];
        return outm;
    }

    static DemoSDK Client(string? level, object? logger)
    {
        var log = M("active", true);
        if (level != null) log["level"] = level;
        if (logger != null) log["logger"] = logger;
        return DemoSDK.TestSDK(M("entity", M("cat", M("c1", M("title", "one")))), M("feature", M("log", log)));
    }

    public static void Main()
    {
        foreach (var (name, level, other) in new (string, string?, string?)[] { ${cases('null', '(', ')')} })
        {
            Console.Error.WriteLine("level-probe: begin " + name);
            var sdk = Client(level, null);
            if (other != null) Client(other, null);
            sdk.Cat().Load(M("id", "c1"), null);
            Console.Error.WriteLine("level-probe: end " + name);
        }

        var taken = 0;
        Action<string, string, Dictionary<string, object?>> logger = (_, _, _) => taken++;
        Client("silent", logger).Cat().Load(M("id", "c1"), null);
        Console.Error.WriteLine("level-probe: supplied " + taken);
    }
}
`


const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

final class LevelProbeTest: XCTestCase {
  func client(_ level: String?, _ logger: ((String, String, VMap) -> Void)?) throws -> DemoSDK {
    let log = vm(("active", .bool(true)))
    if let level = level { log.entries["level"] = .string(level) }
    if let logger = logger { log.entries["logger"] = .nat(logger) }
    return try DemoSDK.testSDK(
      vm(("entity", .map(vm(("cat", .map(vm(("c1", .map(vm(("title", .string("one")))))))))))),
      vm(("feature", .map(vm(("log", .map(log)))))))
  }

  func mark(_ text: String) {
    FileHandle.standardError.write(("level-probe: " + text + "\n").data(using: .utf8)!)
  }

  func testLevelProbe() throws {
    let cases: [(String, String?, String?)] = [${cases('nil', '(', ')')}]
    for (name, level, other) in cases {
      mark("begin " + name)
      let sdk = try client(level, nil)
      if let other = other { _ = try client(other, nil) }
      _ = try sdk.Cat().load(vm(("id", .string("c1"))), nil)
      mark("end " + name)
    }

    var taken = 0
    let sdk = try client("silent", { _, _, _ in taken += 1 })
    _ = try sdk.Cat().load(vm(("id", .string("c1"))), nil)
    mark("supplied \(taken)")
  }
}
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.LevelProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  defp client(log) do
    seed = S.jm(["entity", S.jm(["cat", S.jm(["c1", S.jm(["title", "one"])])])])
    Demo.test(seed, S.jm(["feature", S.jm(["log", S.jm(["active", true] ++ log)])]))
  end

  defp leveled(level), do: client(if level == nil, do: [], else: ["level", level])

  defp mark(text), do: IO.puts(:stderr, "level-probe: " <> text)

  test "level probe" do
    for {name, level, other} <- [${cases('nil', '{', '}')}] do
      mark("begin " <> name)
      sdk = leveled(level)
      if other != nil, do: leveled(other)
      Demo.Entity.Cat.load(Demo.cat(sdk), S.jm(["id", "c1"]))
      mark("end " <> name)
    end

    taken = :counters.new(1, [])
    sdk = client(["level", "silent", "logger", fn _record -> :counters.add(taken, 1, 1) end])
    Demo.Entity.Cat.load(Demo.cat(sdk), S.jm(["id", "c1"]))
    mark("supplied #{:counters.get(taken, 1)}")
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[voxgig.struct :as vs]
         '[sdk.entity.cat :as e-cat])

(defn client [& log]
  (api/test-sdk (vs/jm "entity" (vs/jm "cat" (vs/jm "c1" (vs/jm "title" "one"))))
                (vs/jm "feature" (vs/jm "log" (apply vs/jm "active" true log)))))

(defn leveled [level] (if (nil? level) (client) (client "level" level)))

(defn mark [& text]
  (binding [*out* *err*] (println (apply str "level-probe: " text))))

(doseq [[name level other] [${cases('nil', '[', ']', ' ')}]]
  (mark "begin " name)
  (let [sdk (leveled level)]
    (when other (leveled other))
    (e-cat/load (api/cat sdk nil) (vs/jm "id" "c1") nil))
  (mark "end " name))

(let [taken (atom 0)
      sdk (client "level" "silent" "logger" (fn [_record] (swap! taken inc)))]
  (e-cat/load (api/cat sdk nil) (vs/jm "id" "c1") nil)
  (mark "supplied " @taken))

(let [pieces (atom [])
      text (fn [x] (cond (string? x) x (number? x) (str (char x)) :else (String. ^chars x)))
      stream (proxy [java.io.Writer] []
               (write
                 ([x] (swap! pieces conj (text x)))
                 ([x off len] (swap! pieces conj (subs (text x) off (+ off len)))))
               (flush [])
               (close []))
      whole? (fn [piece] (re-matches #"[^\n]*hook=[^\n]*\n" piece))]
  (binding [*err* stream]
    (e-cat/load (api/cat (client "level" "info") nil) (vs/jm "id" "c1") nil))
  (mark "whole " (count (filter whole? @pieces)) " of " (count @pieces)))
`


const RUST_PROBE = String.raw`
use std::cell::Cell;
use std::rc::Rc;

use demo_sdk::{jo, test_sdk, vfn, DemoEntity, DemoSDK, Value};

fn client(level: Option<&str>, logger: Option<Value>) -> Rc<DemoSDK> {
    let mut log = vec![("active", Value::Bool(true))];
    if let Some(level) = level {
        log.push(("level", Value::str(level)));
    }
    if let Some(logger) = logger {
        log.push(("logger", logger));
    }
    test_sdk(
        jo(vec![("entity", jo(vec![("cat", jo(vec![("c1", jo(vec![("title", Value::str("one"))]))]))]))]),
        jo(vec![("feature", jo(vec![("log", jo(log))]))]),
    )
}

fn load(sdk: &Rc<DemoSDK>) {
    assert!(sdk.cat(Value::Noval).load(jo(vec![("id", Value::str("c1"))]), Value::Noval).is_ok());
}

#[test]
fn level_probe() {
    let cases: Vec<(&str, &str, &str)> = vec![${cases('""', '(', ')')}];
    let named = |level: &'static str| if level.is_empty() { None } else { Some(level) };
    for (name, level, other) in cases {
        eprintln!("level-probe: begin {}", name);
        let sdk = client(named(level), None);
        if let Some(other) = named(other) {
            client(Some(other), None);
        }
        load(&sdk);
        eprintln!("level-probe: end {}", name);
    }

    let taken = Rc::new(Cell::new(0));
    let count = taken.clone();
    let logger = vfn(move |_| {
        count.set(count.get() + 1);
        Value::Noval
    });
    load(&client(Some("silent"), Some(logger)));
    eprintln!("level-probe: supplied {}", taken.get());
}
`


const C_PROBE = String.raw`
#include "sdk.h"
#include "api.h"
#include <stdio.h>

static DemoSDK* client(const char* level, voxgig_value* logger) {
  voxgig_value* log = cmap(1, "active", v_bool(true));
  if (level) setp(log, "level", v_str(level));
  if (logger) setp(log, "logger", logger);
  return test_sdk(cmap(1, "entity", cmap(1, "cat", cmap(1, "c1", cmap(1, "title", v_str("one"))))),
    cmap(1, "feature", cmap(1, "log", log)));
}

static int load(DemoSDK* sdk) {
  Entity* e = demo_cat(sdk, NULL);
  PNError* err = NULL;
  e->vt->load(e, cmap(1, "id", v_str("c1")), v_map(), &err);
  return err ? 1 : 0;
}

static voxgig_value* count(void* ud, voxgig_value* arg) {
  (void)arg;
  (*(int*)ud)++;
  return v_undef();
}

int main(void) {
  const char* cases[][3] = { ${cases('NULL', '{ ', ' }')} };
  int failed = 0;
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    fprintf(stderr, "level-probe: begin %s\n", cases[i][0]);
    DemoSDK* sdk = client(cases[i][1], NULL);
    if (cases[i][2]) client(cases[i][2], NULL);
    failed += load(sdk);
    fprintf(stderr, "level-probe: end %s\n", cases[i][0]);
  }

  static int taken = 0;
  failed += load(client("silent", vfn(count, &taken)));
  fprintf(stderr, "level-probe: supplied %d\n", taken);
  return failed;
}
`


const CPP_PROBE = String.raw`
#include <iostream>
#include <streambuf>
#include <string>
#include <vector>

#include "harness.hpp"

using namespace sdk;

struct Pieces : std::streambuf {
  std::vector<std::string> got;

  std::streamsize xsputn(const char* text, std::streamsize size) override {
    got.emplace_back(text, static_cast<size_t>(size));
    return size;
  }

  int overflow(int c) override {
    if (c != traits_type::eof()) got.emplace_back(1, static_cast<char>(c));
    return c;
  }
};

static std::shared_ptr<DemoSDK> client(const char* level, Value logger) {
  Value log = vmap({{"active", Value(true)}});
  if (level) map_put(log, "level", Value(std::string(level)));
  if (logger.is_injector()) map_put(log, "logger", logger);
  return DemoSDK::testSDK(
    vmap({{"entity", vmap({{"cat", vmap({{"c1", vmap({{"title", Value("one")}})}})}})}}),
    vmap({{"feature", vmap({{"log", log}})}}));
}

int main() {
  const char* cases[][3] = { ${cases('nullptr', '{ ', ' }')} };
  for (const auto& c : cases) {
    std::cerr << "level-probe: begin " << c[0] << std::endl;
    auto sdk = client(c[1], Value::undef());
    if (c[2]) client(c[2], Value::undef());
    sdk->cat()->load(vmap({{"id", Value("c1")}}), vmap());
    std::cerr << "level-probe: end " << c[0] << std::endl;
  }

  int taken = 0;
  vs::Injector count = [&taken](vs::Injection&, const Value&, const std::string&, const Value&) {
    taken++;
    return Value::undef();
  };
  auto sdk = client("silent", Value(count));
  sdk->cat()->load(vmap({{"id", Value("c1")}}), vmap());
  std::cerr << "level-probe: supplied " << taken << std::endl;

  Pieces pieces;
  std::streambuf* stream = std::cerr.rdbuf(&pieces);
  client("info", Value::undef())->cat()->load(vmap({{"id", Value("c1")}}), vmap());
  std::cerr.rdbuf(stream);
  size_t whole = 0;
  for (const std::string& piece : pieces.got) {
    const size_t end = piece.find('\n');
    if (end != std::string::npos && end + 1 == piece.size() && piece.find("hook=") < end) whole++;
  }
  std::cerr << "level-probe: whole " << whole << " of " << pieces.got.size() << std::endl;
  return 0;
}
`


const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const Value = sdk.Value;

fn take(count: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
    const taken: *usize = @ptrCast(@alignCast(count));
    taken.* += 1;
    return h.vnull();
}

fn client(level: ?[]const u8, logger: Value) *sdk.DemoSDK {
    const log = h.jo(&.{.{ "active", h.vbool(true) }});
    if (level) |name| h.setp(log, "level", h.vstr(name));
    if (logger == .function) h.setp(log, "logger", logger);
    const seed = h.jo(&.{.{ "cat", h.jo(&.{.{ "c1", h.jo(&.{.{ "title", h.vstr("one") }}) }}) }});
    return sdk.test_sdk(h.jo(&.{.{ "entity", seed }}), h.jo(&.{.{ "feature", h.jo(&.{.{ "log", log }}) }}));
}

test "level probe" {
    const cases = [_][3]?[]const u8{ ${cases('null', '.{ ', ' }')} };
    for (cases) |c| {
        std.debug.print("level-probe: begin {s}\n", .{c[0].?});
        const db = client(c[1], h.vnull());
        if (c[2]) |other| _ = client(other, h.vnull());
        switch (db.cat(Value{ .null = {} }).load(h.jo(&.{.{ "id", h.vstr("c1") }}), h.omap())) {
            .ok => {},
            .err => return error.LoadFailed,
        }
        std.debug.print("level-probe: end {s}\n", .{c[0].?});
    }

    var taken: usize = 0;
    const silent = client("silent", h.callable(@ptrCast(&taken), take));
    _ = silent.cat(Value{ .null = {} }).load(h.jo(&.{.{ "id", h.vstr("c1") }}), h.omap());
    std.debug.print("level-probe: supplied {d}\n", .{taken});
}
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let client log =
  Sdk_client.test_with
    (jo [("entity", jo [("cat", jo [("c1", jo [("title", Str "one")])])])])
    (jo [("feature", jo [("log", jo (("active", Bool true) :: log))])])

let leveled level = client (if level = "" then [] else [("level", Str level)])

let load c = ignore ((Sdk_client.cat c Noval).e_load (jo [("id", Str "c1")]) (empty_map ()))

let () =
  List.iter (fun (name, level, other) ->
      prerr_endline ("level-probe: begin " ^ name);
      let c = leveled level in
      if other <> "" then ignore (leveled other);
      load c;
      prerr_endline ("level-probe: end " ^ name))
    [${cases('""', '(', ')', '; ')}];

  let taken = ref 0 in
  load (client [("level", Str "silent"); ("logger", vfunc1 (fun _ -> incr taken; Noval))]);
  prerr_endline ("level-probe: supplied " ^ string_of_int !taken)
`


const LEVEL_PROBES: Record<string, string> = {
  node: NODE_PROBE,
  go: GO_PROBE,
  py: PY_PROBE,
  rb: RB_PROBE,
  php: PHP_PROBE,
  perl: PERL_PROBE,
  lua: LUA_PROBE,
  java: JAVA_PROBE,
  kotlin: KOTLIN_PROBE,
  scala: SCALA_PROBE,
  csharp: CSHARP_PROBE,
  swift: SWIFT_PROBE,
  elixir: ELIXIR_PROBE,
  clojure: CLOJURE_PROBE,
  rust: RUST_PROBE,
  c: C_PROBE,
  cpp: CPP_PROBE,
  zig: ZIG_PROBE,
  ocaml: OCAML_PROBE,
}


export {
  LEVEL_PROBES,
  levelFailures,
  levelSummary,
}
