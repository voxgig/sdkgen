// Hook firings counted through a generated SDK in test mode, over one failed
// load: a 404, a hook raising in PreRequest, an error planted at PrePoint,
// and that refusal with a PreDone raising a registered secret, with
// throwing off (late) and on (latethrow).
const HOOK_KINDS = ['load', 'hook', 'refuse', 'late', 'latethrow']

const LATE_KINDS = ['late', 'latethrow']

// Each probe prints `hook-probe: <kind> <PreUnexpected> <PreDone>`.
function hookCounts(out: string): Record<string, string> {
  const found: Record<string, string> = {}
  for (const m of out.matchAll(/hook-probe: ([a-z]+) (\d+) (\d+)/g)) {
    found[m[1]] = m[2] + ' ' + m[3]
  }
  return found
}

function lateErrors(out: string): Record<string, string> {
  const found: Record<string, string> = {}
  for (const m of out.matchAll(/hook-late: ([a-z]+) (.*)/g)) {
    found[m[1]] = m[2].trim()
  }
  return found
}

// A late kind also prints `hook-late: <kind> <error the caller sees|none>`.
function lateFailures(out: string): string[] {
  const seen = lateErrors(out)
  const fails: string[] = []
  for (const kind of LATE_KINDS) {
    const msg = seen[kind]
    if (null == msg) fails.push(kind + ': no hook-late line')
    else if (msg.includes('CANARY_SECRET')) fails.push(kind + ': raw secret reached the caller: ' + msg)
  }
  const thrown = seen.latethrow
  if (null != thrown && !thrown.includes('credential=[redacted]')) {
    fails.push('latethrow: the hook error did not reach the caller cleaned: ' + thrown)
  }
  return fails
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

;(async () => {
  for (const kind of ${JSON.stringify(HOOK_KINDS)}) {
    const client = SDK.test(undefined, { clean: { values: ['CANARY_SECRET'] } })
    let fired = 0
    let done = 0
    let seen = 'none'
    client._features.push({
      name: 'hookprobe',
      PrePoint(ctx) { if ('refuse' === kind || kind.startsWith('late')) ctx.out.point = ctx.error('probe_refused', 'hook-probe refused') },
      PreRequest() { if ('hook' === kind) throw new Error('hook-probe raised') },
      PreUnexpected() { fired++ },
      PreDone() {
        done++
        if (kind.startsWith('late')) throw new Error('credential=CANARY_SECRET')
      },
    })
    try { await client.Cat().load({ id: 'nope' }, 'late' === kind ? { throw: false } : undefined) }
    catch (e) { seen = String(e && e.message) }
    console.log('hook-probe: ' + kind + ' ' + fired + ' ' + done)
    if (kind.startsWith('late')) console.log('hook-late: ' + kind + ' ' + seen)
  }
})()
`


const GO_PROBE = String.raw`package sdktest

import (
	"errors"
	"fmt"
	"strings"
	"testing"

	sdk "GOMODULE"
)

type hookProbe struct {
	sdk.BaseFeature
	kind  string
	fired int
	done  int
}

func (f *hookProbe) PrePoint(ctx *sdk.Context) {
	if f.kind == "refuse" || strings.HasPrefix(f.kind, "late") {
		ctx.Out["point"] = ctx.MakeError("probe_refused", "hook-probe refused")
	}
}

func (f *hookProbe) PreRequest(ctx *sdk.Context) {
	if f.kind == "hook" {
		panic(errors.New("hook-probe raised"))
	}
}

func (f *hookProbe) PreUnexpected(ctx *sdk.Context) { f.fired++ }

func (f *hookProbe) PreDone(ctx *sdk.Context) {
	f.done++
	if strings.HasPrefix(f.kind, "late") {
		panic(errors.New("credential=CANARY_SECRET"))
	}
}

func TestHookProbe(t *testing.T) {
	for _, kind := range []string{"load", "hook", "refuse", "late", "latethrow"} {
		client := sdk.TestSDK(nil, map[string]any{"clean": map[string]any{"values": []any{"CANARY_SECRET"}}})
		probe := &hookProbe{BaseFeature: *sdk.NewBaseFeature(), kind: kind}
		client.Features = append(client.Features, probe)
		var ctrl map[string]any
		if kind == "late" {
			ctrl = map[string]any{"throw": false}
		}
		seen := "none"
		func() {
			defer func() {
				if r := recover(); r != nil {
					seen = fmt.Sprintf("%v", r)
				}
			}()
			if _, err := client.Cat(nil).Load(map[string]any{"id": "nope"}, ctrl); err != nil {
				seen = err.Error()
			}
		}()
		fmt.Printf("hook-probe: %s %d %d\n", kind, probe.fired, probe.done)
		if strings.HasPrefix(kind, "late") {
			fmt.Printf("hook-late: %s %s\n", kind, seen)
		}
	}
}
`


const PY_PROBE = String.raw`
from demo_sdk import DemoSDK


class HookProbe:
    def __init__(self, kind):
        self.kind = kind
        self.fired = 0
        self.done = 0

    def PrePoint(self, ctx):
        if 'refuse' == self.kind or self.kind.startswith('late'):
            ctx.out['point'] = ctx.make_error('probe_refused', 'hook-probe refused')

    def PreRequest(self, ctx):
        if 'hook' == self.kind:
            raise RuntimeError('hook-probe raised')

    def PreUnexpected(self, ctx):
        self.fired += 1

    def PreDone(self, ctx):
        self.done += 1
        if self.kind.startswith('late'):
            raise RuntimeError('credential=CANARY_SECRET')


for kind in ['load', 'hook', 'refuse', 'late', 'latethrow']:
    client = DemoSDK.test(None, {'clean': {'values': ['CANARY_SECRET']}})
    probe = HookProbe(kind)
    client.features.append(probe)
    seen = 'none'
    try:
        client.Cat(None).load({'id': 'nope'}, {'throw': False} if 'late' == kind else None)
    except Exception as err:
        seen = str(err)
    print('hook-probe: %s %d %d' % (kind, probe.fired, probe.done))
    if kind.startswith('late'):
        print('hook-late: %s %s' % (kind, seen))
`


const RB_PROBE = String.raw`
require_relative 'Demo_sdk'

class HookProbe
  attr_reader :fired, :done

  def initialize(kind)
    @kind = kind
    @fired = 0
    @done = 0
  end

  def PrePoint(ctx)
    ctx.out['point'] = ctx.make_error('probe_refused', 'hook-probe refused') if @kind == 'refuse' || @kind.start_with?('late')
  end

  def PreRequest(_ctx)
    raise 'hook-probe raised' if @kind == 'hook'
  end

  def PreUnexpected(_ctx)
    @fired += 1
  end

  def PreDone(_ctx)
    @done += 1
    raise 'credential=CANARY_SECRET' if @kind.start_with?('late')
  end
end

%w[load hook refuse late latethrow].each do |kind|
  client = DemoSDK.test(nil, { 'clean' => { 'values' => ['CANARY_SECRET'] } })
  probe = HookProbe.new(kind)
  client.features << probe
  seen = 'none'
  begin
    client.Cat(nil).load({ 'id' => 'nope' }, kind == 'late' ? { 'throw' => false } : nil)
  rescue StandardError => e
    seen = e.message
  end
  puts "hook-probe: #{kind} #{probe.fired} #{probe.done}"
  puts "hook-late: #{kind} #{seen}" if kind.start_with?('late')
end
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

class HookProbe
{
    public int $fired = 0;
    public int $done = 0;

    public function __construct(private string $kind)
    {
    }

    public function PrePoint($ctx): void
    {
        if ('refuse' === $this->kind || str_starts_with($this->kind, 'late')) {
            $ctx->out['point'] = $ctx->make_error('probe_refused', 'hook-probe refused');
        }
    }

    public function PreRequest($ctx): void
    {
        if ('hook' === $this->kind) {
            throw new \RuntimeException('hook-probe raised');
        }
    }

    public function PreUnexpected($ctx): void
    {
        $this->fired++;
    }

    public function PreDone($ctx): void
    {
        $this->done++;
        if (str_starts_with($this->kind, 'late')) {
            throw new \RuntimeException('credential=CANARY_SECRET');
        }
    }
}

foreach (['load', 'hook', 'refuse', 'late', 'latethrow'] as $kind) {
    $client = DemoSDK::test(null, ['clean' => ['values' => ['CANARY_SECRET']]]);
    $probe = new HookProbe($kind);
    $client->features[] = $probe;
    $seen = 'none';
    try {
        $client->Cat(null)->load(['id' => 'nope'], 'late' === $kind ? ['throw' => false] : null);
    } catch (\Throwable $e) {
        $seen = $e->getMessage();
    }
    echo 'hook-probe: ' . $kind . ' ' . $probe->fired . ' ' . $probe->done . "\n";
    if (str_starts_with($kind, 'late')) {
        echo 'hook-late: ' . $kind . ' ' . $seen . "\n";
    }
}
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use DemoSDK;

package HookProbe;

sub new { my ($class, $kind) = @_; return bless { kind => $kind, fired => 0, done => 0 }, $class }
sub PrePoint {
  my ($self, $ctx) = @_;
  $ctx->{out}{point} = $ctx->make_error('probe_refused', 'hook-probe refused')
    if 'refuse' eq $self->{kind} || $self->{kind} =~ /^late/;
  return;
}
sub PreRequest { my ($self) = @_; die "hook-probe raised\n" if 'hook' eq $self->{kind}; return }
sub PreUnexpected { my ($self) = @_; $self->{fired}++; return }
sub PreDone {
  my ($self) = @_;
  $self->{done}++;
  die "credential=CANARY_SECRET\n" if $self->{kind} =~ /^late/;
  return;
}

package main;

for my $kind (qw(load hook refuse late latethrow)) {
  my $client = DemoSDK->test(undef, { clean => { values => ['CANARY_SECRET'] } });
  my $probe = HookProbe->new($kind);
  push @{ $client->{features} }, $probe;
  my $seen = 'none';
  eval { $client->Cat(undef)->load({ id => 'nope' }, 'late' eq $kind ? { throw => 0 } : undef); 1 }
    or do {
      my $err = $@;
      $seen = ref($err) && eval { $err->can('message') } ? $err->message : "$err";
      $seen =~ s/\s+$//;
    };
  print 'hook-probe: ' . $kind . ' ' . $probe->{fired} . ' ' . $probe->{done} . "\n";
  print 'hook-late: ' . $kind . ' ' . $seen . "\n" if $kind =~ /^late/;
}
`


const LUA_PROBE = String.raw`
local sdk = require("demo_sdk")

for _, kind in ipairs({ "load", "hook", "refuse", "late", "latethrow" }) do
  local client = sdk.test(nil, { clean = { values = { "CANARY_SECRET" } } })
  local probe = { fired = 0, done = 0 }
  function probe:PrePoint(ctx)
    if kind == "refuse" or kind:sub(1, 4) == "late" then
      ctx.out["point"] = ctx:make_error("probe_refused", "hook-probe refused")
    end
  end
  function probe:PreRequest(ctx)
    if kind == "hook" then error("hook-probe raised", 0) end
  end
  function probe:PreUnexpected(ctx)
    self.fired = self.fired + 1
  end
  function probe:PreDone(ctx)
    self.done = self.done + 1
    if kind:sub(1, 4) == "late" then error("credential=CANARY_SECRET", 0) end
  end
  table.insert(client.features, probe)
  local ctrl = nil
  if kind == "late" then ctrl = { throw = false } end
  local ok, res, err = pcall(function() return client:Cat(nil):load({ id = "nope" }, ctrl) end)
  local seen = "none"
  if not ok then err = res end
  if err ~= nil then seen = type(err) == "table" and tostring(err.message) or tostring(err) end
  print("hook-probe: " .. kind .. " " .. probe.fired .. " " .. probe.done)
  if kind:sub(1, 4) == "late" then print("hook-late: " .. kind .. " " .. seen) end
end
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.HookProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  test "hook probe" do
    for kind <- ["load", "hook", "refuse", "late", "latethrow"] do
      Process.put(:hook_probe, 0)
      Process.put(:hook_probe_done, 0)
      sdk = Demo.test(nil, S.jm(["clean", S.jm(["values", S.jt(["CANARY_SECRET"])])]))
      late = String.starts_with?(kind, "late")

      probe =
        S.jm([
          "name", "hookprobe",
          "PrePoint", fn ctx ->
            if kind == "refuse" or late do
              err = Demo.Context.make_error(ctx, "probe_refused", "hook-probe refused")
              S.setprop(S.getprop(ctx, "out"), "point", err)
            end
          end,
          "PreRequest", fn _ctx -> if kind == "hook", do: raise("hook-probe raised") end,
          "PreUnexpected", fn _ctx -> Process.put(:hook_probe, Process.get(:hook_probe) + 1) end,
          "PreDone", fn _ctx ->
            Process.put(:hook_probe_done, Process.get(:hook_probe_done) + 1)
            if late, do: raise("credential=CANARY_SECRET")
          end
        ])

      S.setprop(sdk, "features", (S.getprop(sdk, "features") || []) ++ [probe])
      ctrl = if kind == "late", do: S.jm(["throw", false]), else: nil

      seen =
        try do
          Demo.Entity.Cat.load(Demo.cat(sdk), S.jm(["id", "nope"]), ctrl)
          "none"
        rescue
          e -> Exception.message(e)
        end

      IO.puts("hook-probe: #{kind} #{Process.get(:hook_probe)} #{Process.get(:hook_probe_done)}")
      if late, do: IO.puts("hook-late: #{kind} #{seen}")
    end
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[sdk.core :as core]
         '[voxgig.struct :as vs]
         '[sdk.entity.cat :as e-cat])

(doseq [kind ["load" "hook" "refuse" "late" "latethrow"]]
  (let [sdk (api/test-sdk nil (vs/jm "clean" (vs/jm "values" (vs/jt "CANARY_SECRET"))))
        late (.startsWith ^String kind "late")
        seen (atom "none")
        fired (atom 0)
        done (atom 0)
        probe (atom {:name "hookprobe"
                     "PrePoint" (fn [ctx] (when (or (= "refuse" kind) late)
                                           (core/out-set! ctx "point"
                                                          (core/ctx-error ctx "probe_refused" "hook-probe refused"))))
                     "PreRequest" (fn [_] (when (= "hook" kind) (throw (ex-info "hook-probe raised" {}))))
                     "PreUnexpected" (fn [_] (swap! fired inc))
                     "PreDone" (fn [_]
                                 (swap! done inc)
                                 (when late (throw (ex-info "credential=CANARY_SECRET" {}))))})]
    (swap! (:features sdk) conj probe)
    (try
      (e-cat/load (api/cat sdk nil) (vs/jm "id" "nope") (when (= "late" kind) (vs/jm "throw" false)))
      (catch Throwable e (reset! seen (.getMessage e))))
    (println (str "hook-probe: " kind " " @fired " " @done))
    (when late (println (str "hook-late: " kind " " @seen)))))
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let () =
  List.iter (fun kind ->
    let client = Sdk_client.test_with Noval (jo [("clean", jo [("values", ja [Str "CANARY_SECRET"])])]) in
    let late = String.length kind >= 4 && String.sub kind 0 4 = "late" in
    let fired = ref 0 in
    let done_ = ref 0 in
    let probe = {
      f_name = "hookprobe"; f_version = "0.0.1"; f_active = true; f_options = Noval;
      f_init = (fun _ _ -> ());
      f_hook = (fun name ctx ->
        if name = "PrePoint" && (kind = "refuse" || late) then
          Hashtbl.replace ctx.c_out "point"
            (OErr (ctx_make_error ctx "probe_refused" "hook-probe refused"));
        if name = "PreRequest" && kind = "hook" then failwith "hook-probe raised";
        if name = "PreUnexpected" then incr fired;
        if name = "PreDone" then begin
          incr done_;
          if late then failwith "credential=CANARY_SECRET"
        end);
    } in
    client.cl_features <- client.cl_features @ [probe];
    let ctrl = if kind = "late" then jo [("throw", Bool false)] else empty_map () in
    let seen =
      (try ignore ((Sdk_client.cat client Noval).e_load (jo [("id", Str "nope")]) ctrl); "none"
       with
       | Sdk_error_exc e -> e.err_msg
       | e -> Printexc.to_string e) in
    Printf.printf "hook-probe: %s %d %d\n%!" kind !fired !done_;
    if late then Printf.printf "hook-late: %s %s\n%!" kind seen)
    ["load"; "hook"; "refuse"; "late"; "latethrow"]
`


const JAVA_PROBE = String.raw`
import java.util.*;
import voxgig.demosdk.core.*;
import voxgig.demosdk.feature.BaseFeature;

public class HookProbe {
  public static final class Probe extends BaseFeature {
    final String kind;
    int fired = 0;
    int done = 0;

    Probe(String kind) {
      super("hookprobe", "0.0.1", true);
      this.kind = kind;
    }

    @Override
    public void prePoint(Context ctx) {
      if ("refuse".equals(kind) || kind.startsWith("late")) ctx.out.put("point", ctx.makeError("probe_refused", "hook-probe refused"));
    }

    @Override
    public void preRequest(Context ctx) {
      if ("hook".equals(kind)) throw new RuntimeException("hook-probe raised");
    }

    @Override
    public void preUnexpected(Context ctx) { fired++; }

    @Override
    public void preDone(Context ctx) {
      done++;
      if (kind.startsWith("late")) throw new RuntimeException("credential=CANARY_SECRET");
    }
  }

  public static void main(String[] args) {
    for (String kind : new String[] { "load", "hook", "refuse", "late", "latethrow" }) {
      Probe probe = new Probe(kind);
      Map<String, Object> feature = new LinkedHashMap<>();
      feature.put("test", new LinkedHashMap<>(Map.of("active", true)));
      Map<String, Object> opts = new LinkedHashMap<>();
      opts.put("feature", feature);
      opts.put("extend", new ArrayList<Object>(List.of(probe)));
      opts.put("clean", new LinkedHashMap<>(Map.of("values", List.of("CANARY_SECRET"))));
      Map<String, Object> match = new LinkedHashMap<>();
      match.put("id", "nope");
      Map<String, Object> ctrl = null;
      if ("late".equals(kind)) {
        ctrl = new LinkedHashMap<>();
        ctrl.put("throw", false);
      }
      String seen = "none";
      try {
        new DemoSDK(opts).cat(null).load(match, ctrl);
      }
      catch (RuntimeException e) {
        seen = e.getMessage();
      }
      System.out.println("hook-probe: " + kind + " " + probe.fired + " " + probe.done);
      if (kind.startsWith("late")) System.out.println("hook-late: " + kind + " " + seen);
    }
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.Context
import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.feature.BaseFeature

class HookProbe {
  class Probe(val kind: String) : BaseFeature("hookprobe", "0.0.1", true) {
    var fired = 0
    var done = 0

    override fun prePoint(ctx: Context) {
      if ("refuse" == kind || kind.startsWith("late")) ctx.out["point"] = ctx.makeError("probe_refused", "hook-probe refused")
    }

    override fun preRequest(ctx: Context) {
      if ("hook" == kind) throw RuntimeException("hook-probe raised")
    }

    override fun preUnexpected(ctx: Context) { fired++ }

    override fun preDone(ctx: Context) {
      done++
      if (kind.startsWith("late")) throw RuntimeException("credential=CANARY_SECRET")
    }
  }

  @Test
  fun hookProbe() {
    for (kind in listOf("load", "hook", "refuse", "late", "latethrow")) {
      val probe = Probe(kind)
      val client = DemoSDK(linkedMapOf<String, Any?>(
        "feature" to linkedMapOf<String, Any?>("test" to linkedMapOf<String, Any?>("active" to true)),
        "extend" to mutableListOf<Any?>(probe),
        "clean" to linkedMapOf<String, Any?>("values" to listOf("CANARY_SECRET")),
      ))
      val ctrl = if ("late" == kind) linkedMapOf<String, Any?>("throw" to false) else null
      var seen = "none"
      try {
        client.cat(null).load(linkedMapOf<String, Any?>("id" to "nope"), ctrl)
      } catch (e: RuntimeException) {
        seen = e.message ?: ""
      }
      println("hook-probe: " + kind + " " + probe.fired + " " + probe.done)
      if (kind.startsWith("late")) println("hook-late: " + kind + " " + seen)
    }
  }
}
`


const SCALA_PROBE = String.raw`
import java.util.{ArrayList, LinkedHashMap}
import voxgig.demosdk.core.{Context, DemoSDK}
import voxgig.demosdk.feature.BaseFeature

object HookProbeMain {
  final class Probe(kind: String) extends BaseFeature("hookprobe", "0.0.1", true) {
    var fired = 0
    var done = 0

    override def prePoint(ctx: Context): Unit =
      if ("refuse" == kind || kind.startsWith("late")) ctx.out.put("point", ctx.makeError("probe_refused", "hook-probe refused"))

    override def preRequest(ctx: Context): Unit =
      if ("hook" == kind) throw new RuntimeException("hook-probe raised")

    override def preUnexpected(ctx: Context): Unit = fired += 1

    override def preDone(ctx: Context): Unit = {
      done += 1
      if (kind.startsWith("late")) throw new RuntimeException("credential=CANARY_SECRET")
    }
  }

  def main(args: Array[String]): Unit = {
    for (kind <- List("load", "hook", "refuse", "late", "latethrow")) {
      val probe = new Probe(kind)
      val test = new LinkedHashMap[String, Object]()
      test.put("active", java.lang.Boolean.TRUE)
      val feature = new LinkedHashMap[String, Object]()
      feature.put("test", test)
      val extend = new ArrayList[Object]()
      extend.add(probe)
      val opts = new LinkedHashMap[String, Object]()
      opts.put("feature", feature)
      opts.put("extend", extend)
      val values = new ArrayList[Object]()
      values.add("CANARY_SECRET")
      val clean = new LinkedHashMap[String, Object]()
      clean.put("values", values)
      opts.put("clean", clean)
      val matcher = new LinkedHashMap[String, Object]()
      matcher.put("id", "nope")
      val ctrl: LinkedHashMap[String, Object] =
        if ("late" == kind) { val c = new LinkedHashMap[String, Object](); c.put("throw", java.lang.Boolean.FALSE); c }
        else null
      var seen = "none"
      try new DemoSDK(opts).cat(null).load(matcher, ctrl)
      catch { case e: RuntimeException => seen = e.getMessage }
      println("hook-probe: " + kind + " " + probe.fired + " " + probe.done)
      if (kind.startsWith("late")) println("hook-late: " + kind + " " + seen)
    }
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;
using DemoSdk.Feature;

public static class HookProbe
{
    private sealed class Probe : BaseFeature
    {
        private readonly string _kind;
        public int Fired;
        public int Done;

        public Probe(string kind)
        {
            Name = "hookprobe";
            Version = "0.0.1";
            Active = true;
            _kind = kind;
        }

        public override void PrePoint(Context ctx)
        {
            if ("refuse" == _kind || _kind.StartsWith("late")) ctx.Out["point"] = ctx.MakeError("probe_refused", "hook-probe refused");
        }

        public override void PreRequest(Context ctx)
        {
            if ("hook" == _kind) throw new Exception("hook-probe raised");
        }

        public override void PreUnexpected(Context ctx) => Fired++;

        public override void PreDone(Context ctx)
        {
            Done++;
            if (_kind.StartsWith("late")) throw new Exception("credential=CANARY_SECRET");
        }
    }

    public static void Main()
    {
        foreach (var kind in new[] { "load", "hook", "refuse", "late", "latethrow" })
        {
            var probe = new Probe(kind);
            var client = new DemoSDK(new Dictionary<string, object?>
            {
                ["feature"] = new Dictionary<string, object?>
                {
                    ["test"] = new Dictionary<string, object?> { ["active"] = true },
                },
                ["extend"] = new List<object?> { probe },
                ["clean"] = new Dictionary<string, object?> { ["values"] = new List<object?> { "CANARY_SECRET" } },
            });
            var ctrl = "late" == kind ? new Dictionary<string, object?> { ["throw"] = false } : null;
            var seen = "none";
            try
            {
                client.Cat().Load(new Dictionary<string, object?> { ["id"] = "nope" }, ctrl);
            }
            catch (Exception e)
            {
                seen = e.Message;
            }
            Console.WriteLine("hook-probe: " + kind + " " + probe.Fired + " " + probe.Done);
            if (kind.StartsWith("late")) Console.WriteLine("hook-late: " + kind + " " + seen);
        }
    }
}
`


// A swift, rust, c or zig hook cannot throw, so those probes have no hook kind.
const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

final class HookProbeTest: XCTestCase {
  final class Probe: BaseFeature {
    let kind: String
    var fired = 0
    var done = 0

    init(_ kind: String) {
      self.kind = kind
      super.init()
      self.name = "hookprobe"
      self.active = true
    }

    override func prePoint(_ ctx: Context) {
      if kind == "refuse" { ctx.out["point"] = ctx.makeError("probe_refused", "hook-probe refused") }
    }

    override func preUnexpected(_ ctx: Context) { fired += 1 }
    override func preDone(_ ctx: Context) { done += 1 }
  }

  func testHookProbe() throws {
    for kind in ["load", "refuse"] {
      let probe = Probe(kind)
      let opts = vm(
        ("feature", .map(vm(("test", .map(vm(("active", .bool(true)))))))),
        ("extend", .list(VList([.nat(probe)]))))
      _ = try? DemoSDK(opts).Cat(nil).load(vm(("id", .string("nope"))), nil)
      print("hook-probe: \(kind) \(probe.fired) \(probe.done)")
    }
  }
}
`


const RUST_PROBE = String.raw`
use std::cell::RefCell;
use std::rc::Rc;

use demo_sdk::core::helpers::jo;
use demo_sdk::core::types::OutVal;
use demo_sdk::{Context, DemoEntity, DemoSDK, Feature, FeatureRef, Value};

struct Probe {
    kind: &'static str,
    counts: Rc<RefCell<(u32, u32)>>,
}

impl Feature for Probe {
    fn name(&self) -> String {
        "hookprobe".to_string()
    }
    fn active(&self) -> bool {
        true
    }
    fn pre_point(&mut self, ctx: &Rc<Context>) {
        if "refuse" == self.kind {
            ctx.out_set("point", OutVal::Err(ctx.make_error("probe_refused", "hook-probe refused")));
        }
    }
    fn pre_unexpected(&mut self, _ctx: &Rc<Context>) {
        self.counts.borrow_mut().0 += 1;
    }
    fn pre_done(&mut self, _ctx: &Rc<Context>) {
        self.counts.borrow_mut().1 += 1;
    }
}

#[test]
fn hook_probe() {
    for kind in ["load", "refuse"] {
        let counts = Rc::new(RefCell::new((0, 0)));
        let opts = jo(vec![("feature", jo(vec![("test", jo(vec![("active", Value::Bool(true))]))]))]);
        let client = DemoSDK::new(opts).unwrap();
        let probe: FeatureRef = Rc::new(RefCell::new(Probe { kind, counts: counts.clone() }));
        client.features.borrow_mut().push(probe);
        let _ = client.cat(Value::Noval).load(jo(vec![("id", Value::str("nope"))]), Value::Noval);
        let (fired, done) = *counts.borrow();
        println!("hook-probe: {} {} {}", kind, fired, done);
    }
}
`


const C_PROBE = String.raw`
#include "sdk.h"
#include "api.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  Feature base;
  const char* kind;
  int fired;
  int done;
} HookProbe;

static const char* probe_name(Feature* f) { (void)f; return "hookprobe"; }
static bool probe_active(Feature* f) { (void)f; return true; }
static voxgig_value* probe_add_options(Feature* f) { (void)f; return NULL; }
static void probe_init(Feature* f, Context* ctx, voxgig_value* options) {
  (void)f; (void)ctx; (void)options;
}
static void probe_hook(Feature* f, const char* name, Context* ctx) {
  HookProbe* p = (HookProbe*)f;
  if (0 == strcmp(name, "PrePoint") && 0 == strcmp(p->kind, "refuse")) {
    ctx_out_set_point_err(ctx, context_make_error(ctx, "probe_refused", "hook-probe refused"));
  } else if (0 == strcmp(name, "PreUnexpected")) {
    p->fired++;
  } else if (0 == strcmp(name, "PreDone")) {
    p->done++;
  }
}

static const FeatureVT PROBE_VT = {
  probe_name, probe_active, probe_add_options, probe_init, probe_hook, NULL,
};

int main(void) {
  const char* kinds[] = { "load", "refuse" };
  for (int i = 0; i < 2; i++) {
    DemoSDK* sdk = demo_sdk_new(cmap(1, "feature", cmap(1, "test", cmap(1, "active", v_bool(true)))), NULL);
    HookProbe* p = (HookProbe*)calloc(1, sizeof(HookProbe));
    p->base.vt = &PROBE_VT;
    p->kind = kinds[i];
    sdk_features_push(sdk, (Feature*)p);
    Entity* e = demo_cat(sdk, NULL);
    PNError* err = NULL;
    e->vt->load(e, cmap(1, "id", v_str("nope")), v_map(), &err);
    printf("hook-probe: %s %d %d\n", kinds[i], p->fired, p->done);
  }
  return 0;
}
`


const CPP_PROBE = String.raw`
#include <iostream>
#include <stdexcept>
#include <string>

#include "harness.hpp"

using namespace sdk;

class Probe : public BaseFeature {
public:
  std::string kind;
  int fired = 0;
  int done = 0;
  explicit Probe(std::string kind_) : BaseFeature("hookprobe", "0.0.1", true), kind(kind_) {}
  void prePoint(CtxPtr ctx) override {
    if ("refuse" == kind || 0 == kind.rfind("late", 0)) ctx->out.pointError = ctx->makeError("probe_refused", "hook-probe refused");
  }
  void preRequest(CtxPtr ctx) override {
    if ("hook" == kind) throw std::runtime_error("hook-probe raised");
  }
  void preUnexpected(CtxPtr ctx) override { fired++; }
  void preDone(CtxPtr ctx) override {
    done++;
    if (0 == kind.rfind("late", 0)) throw std::runtime_error("credential=CANARY_SECRET");
  }
};

int main() {
  for (const std::string kind : { "load", "hook", "refuse", "late", "latethrow" }) {
    auto client = std::make_shared<DemoSDK>(vmap({
      {"feature", vmap({{"test", vmap({{"active", Value(true)}})}})},
      {"clean", vmap({{"values", vlist({Value(std::string("CANARY_SECRET"))})}})}}));
    auto probe = std::make_shared<Probe>(kind);
    client->getRootCtx()->utility->featureAdd(client->getRootCtx(), probe);
    std::string seen = "none";
    try {
      client->cat()->load(vmap({{"id", Value(std::string("nope"))}}),
        "late" == kind ? vmap({{"throw", Value(false)}}) : vmap());
    }
    catch (const SdkErrorPtr& e) {
      seen = e->msg;
    }
    catch (const std::exception& e) {
      seen = e.what();
    }
    catch (...) {
      seen = "unknown";
    }
    std::cout << "hook-probe: " << kind << " " << probe->fired << " " << probe->done << std::endl;
    if (0 == kind.rfind("late", 0)) std::cout << "hook-late: " << kind << " " << seen << std::endl;
  }
  return 0;
}
`


const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const Value = sdk.Value;

const Probe = struct {
    kind: []const u8,
    fired: usize = 0,
    done: usize = 0,

    fn self_of(p: *anyopaque) *Probe {
        return @ptrCast(@alignCast(p));
    }
    fn vname(_: *anyopaque) []const u8 {
        return "hookprobe";
    }
    fn vactive(_: *anyopaque) bool {
        return true;
    }
    fn vaddopts(_: *anyopaque) Value {
        return Value{ .null = {} };
    }
    fn vinit(_: *anyopaque, _: *sdk.Context, _: Value) void {}
    fn vdispatch(p: *anyopaque, hook: []const u8, c: *sdk.Context) void {
        const self = self_of(p);
        if (std.mem.eql(u8, hook, "PrePoint") and std.mem.eql(u8, self.kind, "refuse")) {
            c.out_set("point", .{ .err = c.make_error("probe_refused", "hook-probe refused") });
        } else if (std.mem.eql(u8, hook, "PreUnexpected")) {
            self.fired += 1;
        } else if (std.mem.eql(u8, hook, "PreDone")) {
            self.done += 1;
        }
    }
    const vtable = sdk.Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

test "hook probe" {
    for ([_][]const u8{ "load", "refuse" }) |kind| {
        const probe = h.A().create(Probe) catch unreachable;
        probe.* = .{ .kind = kind };
        const opts = h.jo(&.{.{ "feature", h.jo(&.{.{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) }}) }});
        const client = sdk.SDK.new_with(opts, &.{.{ .ptr = @ptrCast(probe), .vtable = &Probe.vtable }}).ok;
        _ = client.cat(Value{ .null = {} }).load(h.jo(&.{.{ "id", h.vstr("nope") }}), h.omap());
        std.debug.print("hook-probe: {s} {d} {d}\n", .{ kind, probe.fired, probe.done });
    }
}
`


// Every target's probe, each driving the kinds its hooks can reach.
const HOOK_PROBES: Record<string, string> = {
  node: NODE_PROBE,
  go: GO_PROBE,
  py: PY_PROBE,
  rb: RB_PROBE,
  php: PHP_PROBE,
  perl: PERL_PROBE,
  lua: LUA_PROBE,
  elixir: ELIXIR_PROBE,
  clojure: CLOJURE_PROBE,
  ocaml: OCAML_PROBE,
  java: JAVA_PROBE,
  kotlin: KOTLIN_PROBE,
  scala: SCALA_PROBE,
  csharp: CSHARP_PROBE,
  swift: SWIFT_PROBE,
  rust: RUST_PROBE,
  c: C_PROBE,
  cpp: CPP_PROBE,
  zig: ZIG_PROBE,
}


// The kinds each probe can drive: a hook in these targets cannot throw.
const NO_THROW = ['swift', 'rust', 'c', 'zig']

function hookKinds(target: string): string[] {
  return NO_THROW.includes(target) ? HOOK_KINDS.filter((k) => 'hook' !== k && !LATE_KINDS.includes(k)) :
    HOOK_KINDS
}

function lateProbed(target: string): boolean {
  return !NO_THROW.includes(target)
}


export {
  HOOK_KINDS,
  hookKinds,
  HOOK_PROBES,
  hookCounts,
  lateFailures,
  lateProbed,
}
