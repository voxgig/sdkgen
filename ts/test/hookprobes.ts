// Hook firings counted through a generated SDK in test mode, over one failed
// load: a 404, a hook raising in PreRequest, and an error planted at PrePoint.
const HOOK_KINDS = ['load', 'hook', 'refuse']

// Each probe prints `hook-probe: <kind> <PreUnexpected> <PreDone>`.
function hookCounts(out: string): Record<string, string> {
  const found: Record<string, string> = {}
  for (const m of out.matchAll(/hook-probe: ([a-z]+) (\d+) (\d+)/g)) {
    found[m[1]] = m[2] + ' ' + m[3]
  }
  return found
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

;(async () => {
  for (const kind of ${JSON.stringify(HOOK_KINDS)}) {
    const client = SDK.test()
    let fired = 0
    let done = 0
    client._features.push({
      name: 'hookprobe',
      PrePoint(ctx) { if ('refuse' === kind) ctx.out.point = ctx.error('probe_refused', 'hook-probe refused') },
      PreRequest() { if ('hook' === kind) throw new Error('hook-probe raised') },
      PreUnexpected() { fired++ },
      PreDone() { done++ },
    })
    try { await client.Cat().load({ id: 'nope' }) } catch (e) { }
    console.log('hook-probe: ' + kind + ' ' + fired + ' ' + done)
  }
})()
`


const GO_PROBE = String.raw`package sdktest

import (
	"errors"
	"fmt"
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
	if f.kind == "refuse" {
		ctx.Out["point"] = ctx.MakeError("probe_refused", "hook-probe refused")
	}
}

func (f *hookProbe) PreRequest(ctx *sdk.Context) {
	if f.kind == "hook" {
		panic(errors.New("hook-probe raised"))
	}
}

func (f *hookProbe) PreUnexpected(ctx *sdk.Context) { f.fired++ }

func (f *hookProbe) PreDone(ctx *sdk.Context) { f.done++ }

func TestHookProbe(t *testing.T) {
	for _, kind := range []string{"load", "hook", "refuse"} {
		client := sdk.TestSDK(nil, nil)
		probe := &hookProbe{BaseFeature: *sdk.NewBaseFeature(), kind: kind}
		client.Features = append(client.Features, probe)
		client.Cat(nil).Load(map[string]any{"id": "nope"}, nil)
		fmt.Printf("hook-probe: %s %d %d\n", kind, probe.fired, probe.done)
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
        if 'refuse' == self.kind:
            ctx.out['point'] = ctx.make_error('probe_refused', 'hook-probe refused')

    def PreRequest(self, ctx):
        if 'hook' == self.kind:
            raise RuntimeError('hook-probe raised')

    def PreUnexpected(self, ctx):
        self.fired += 1

    def PreDone(self, ctx):
        self.done += 1


for kind in ['load', 'hook', 'refuse']:
    client = DemoSDK.test(None, None)
    probe = HookProbe(kind)
    client.features.append(probe)
    try:
        client.Cat(None).load({'id': 'nope'}, None)
    except Exception:
        pass
    print('hook-probe: %s %d %d' % (kind, probe.fired, probe.done))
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
    ctx.out['point'] = ctx.make_error('probe_refused', 'hook-probe refused') if @kind == 'refuse'
  end

  def PreRequest(_ctx)
    raise 'hook-probe raised' if @kind == 'hook'
  end

  def PreUnexpected(_ctx)
    @fired += 1
  end

  def PreDone(_ctx)
    @done += 1
  end
end

%w[load hook refuse].each do |kind|
  client = DemoSDK.test(nil, nil)
  probe = HookProbe.new(kind)
  client.features << probe
  begin
    client.Cat(nil).load({ 'id' => 'nope' }, nil)
  rescue StandardError
    nil
  end
  puts "hook-probe: #{kind} #{probe.fired} #{probe.done}"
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
        if ('refuse' === $this->kind) {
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
    }
}

foreach (['load', 'hook', 'refuse'] as $kind) {
    $client = DemoSDK::test(null, null);
    $probe = new HookProbe($kind);
    $client->features[] = $probe;
    try {
        $client->Cat(null)->load(['id' => 'nope'], null);
    } catch (\Throwable $e) {
    }
    echo 'hook-probe: ' . $kind . ' ' . $probe->fired . ' ' . $probe->done . "\n";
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
    if 'refuse' eq $self->{kind};
  return;
}
sub PreRequest { my ($self) = @_; die "hook-probe raised\n" if 'hook' eq $self->{kind}; return }
sub PreUnexpected { my ($self) = @_; $self->{fired}++; return }
sub PreDone { my ($self) = @_; $self->{done}++; return }

package main;

for my $kind (qw(load hook refuse)) {
  my $client = DemoSDK->test(undef, undef);
  my $probe = HookProbe->new($kind);
  push @{ $client->{features} }, $probe;
  eval { $client->Cat(undef)->load({ id => 'nope' }, undef); 1 };
  print 'hook-probe: ' . $kind . ' ' . $probe->{fired} . ' ' . $probe->{done} . "\n";
}
`


const LUA_PROBE = String.raw`
local sdk = require("demo_sdk")

for _, kind in ipairs({ "load", "hook", "refuse" }) do
  local client = sdk.test(nil, nil)
  local probe = { fired = 0, done = 0 }
  function probe:PrePoint(ctx)
    if kind == "refuse" then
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
  end
  table.insert(client.features, probe)
  pcall(function() return client:Cat(nil):load({ id = "nope" }, nil) end)
  print("hook-probe: " .. kind .. " " .. probe.fired .. " " .. probe.done)
end
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.HookProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  test "hook probe" do
    for kind <- ["load", "hook", "refuse"] do
      Process.put(:hook_probe, 0)
      Process.put(:hook_probe_done, 0)
      sdk = Demo.test(nil, nil)

      probe =
        S.jm([
          "name", "hookprobe",
          "PrePoint", fn ctx ->
            if kind == "refuse" do
              err = Demo.Context.make_error(ctx, "probe_refused", "hook-probe refused")
              S.setprop(S.getprop(ctx, "out"), "point", err)
            end
          end,
          "PreRequest", fn _ctx -> if kind == "hook", do: raise("hook-probe raised") end,
          "PreUnexpected", fn _ctx -> Process.put(:hook_probe, Process.get(:hook_probe) + 1) end,
          "PreDone", fn _ctx -> Process.put(:hook_probe_done, Process.get(:hook_probe_done) + 1) end
        ])

      S.setprop(sdk, "features", (S.getprop(sdk, "features") || []) ++ [probe])

      try do
        Demo.Entity.Cat.load(Demo.cat(sdk), S.jm(["id", "nope"]))
      rescue
        _ -> nil
      end

      IO.puts("hook-probe: #{kind} #{Process.get(:hook_probe)} #{Process.get(:hook_probe_done)}")
    end
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[sdk.core :as core]
         '[voxgig.struct :as vs]
         '[sdk.entity.cat :as e-cat])

(doseq [kind ["load" "hook" "refuse"]]
  (let [sdk (api/test-sdk nil nil)
        fired (atom 0)
        done (atom 0)
        probe (atom {:name "hookprobe"
                     "PrePoint" (fn [ctx] (when (= "refuse" kind)
                                           (core/out-set! ctx "point"
                                                          (core/ctx-error ctx "probe_refused" "hook-probe refused"))))
                     "PreRequest" (fn [_] (when (= "hook" kind) (throw (ex-info "hook-probe raised" {}))))
                     "PreUnexpected" (fn [_] (swap! fired inc))
                     "PreDone" (fn [_] (swap! done inc))})]
    (swap! (:features sdk) conj probe)
    (try
      (e-cat/load (api/cat sdk nil) (vs/jm "id" "nope") nil)
      (catch Throwable _ nil))
    (println (str "hook-probe: " kind " " @fired " " @done))))
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let () =
  List.iter (fun kind ->
    let client = Sdk_client.test_with Noval Noval in
    let fired = ref 0 in
    let done_ = ref 0 in
    let probe = {
      f_name = "hookprobe"; f_version = "0.0.1"; f_active = true; f_options = Noval;
      f_init = (fun _ _ -> ());
      f_hook = (fun name ctx ->
        if name = "PrePoint" && kind = "refuse" then
          Hashtbl.replace ctx.c_out "point"
            (OErr (ctx_make_error ctx "probe_refused" "hook-probe refused"));
        if name = "PreRequest" && kind = "hook" then failwith "hook-probe raised";
        if name = "PreUnexpected" then incr fired;
        if name = "PreDone" then incr done_);
    } in
    client.cl_features <- client.cl_features @ [probe];
    (try ignore ((Sdk_client.cat client Noval).e_load (jo [("id", Str "nope")]) (empty_map ()))
     with _ -> ());
    Printf.printf "hook-probe: %s %d %d\n%!" kind !fired !done_)
    ["load"; "hook"; "refuse"]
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
      if ("refuse".equals(kind)) ctx.out.put("point", ctx.makeError("probe_refused", "hook-probe refused"));
    }

    @Override
    public void preRequest(Context ctx) {
      if ("hook".equals(kind)) throw new RuntimeException("hook-probe raised");
    }

    @Override
    public void preUnexpected(Context ctx) { fired++; }

    @Override
    public void preDone(Context ctx) { done++; }
  }

  public static void main(String[] args) {
    for (String kind : new String[] { "load", "hook", "refuse" }) {
      Probe probe = new Probe(kind);
      Map<String, Object> feature = new LinkedHashMap<>();
      feature.put("test", new LinkedHashMap<>(Map.of("active", true)));
      Map<String, Object> opts = new LinkedHashMap<>();
      opts.put("feature", feature);
      opts.put("extend", new ArrayList<Object>(List.of(probe)));
      Map<String, Object> match = new LinkedHashMap<>();
      match.put("id", "nope");
      try {
        new DemoSDK(opts).cat(null).load(match, null);
      }
      catch (RuntimeException e) {
      }
      System.out.println("hook-probe: " + kind + " " + probe.fired + " " + probe.done);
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
      if ("refuse" == kind) ctx.out["point"] = ctx.makeError("probe_refused", "hook-probe refused")
    }

    override fun preRequest(ctx: Context) {
      if ("hook" == kind) throw RuntimeException("hook-probe raised")
    }

    override fun preUnexpected(ctx: Context) { fired++ }

    override fun preDone(ctx: Context) { done++ }
  }

  @Test
  fun hookProbe() {
    for (kind in listOf("load", "hook", "refuse")) {
      val probe = Probe(kind)
      val client = DemoSDK(linkedMapOf<String, Any?>(
        "feature" to linkedMapOf<String, Any?>("test" to linkedMapOf<String, Any?>("active" to true)),
        "extend" to mutableListOf<Any?>(probe),
      ))
      try {
        client.cat(null).load(linkedMapOf<String, Any?>("id" to "nope"), null)
      } catch (e: RuntimeException) {
      }
      println("hook-probe: " + kind + " " + probe.fired + " " + probe.done)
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
      if ("refuse" == kind) ctx.out.put("point", ctx.makeError("probe_refused", "hook-probe refused"))

    override def preRequest(ctx: Context): Unit =
      if ("hook" == kind) throw new RuntimeException("hook-probe raised")

    override def preUnexpected(ctx: Context): Unit = fired += 1

    override def preDone(ctx: Context): Unit = done += 1
  }

  def main(args: Array[String]): Unit = {
    for (kind <- List("load", "hook", "refuse")) {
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
      val matcher = new LinkedHashMap[String, Object]()
      matcher.put("id", "nope")
      try new DemoSDK(opts).cat(null).load(matcher, null)
      catch { case _: RuntimeException => () }
      println("hook-probe: " + kind + " " + probe.fired + " " + probe.done)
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
            if ("refuse" == _kind) ctx.Out["point"] = ctx.MakeError("probe_refused", "hook-probe refused");
        }

        public override void PreRequest(Context ctx)
        {
            if ("hook" == _kind) throw new Exception("hook-probe raised");
        }

        public override void PreUnexpected(Context ctx) => Fired++;

        public override void PreDone(Context ctx) => Done++;
    }

    public static void Main()
    {
        foreach (var kind in new[] { "load", "hook", "refuse" })
        {
            var probe = new Probe(kind);
            var client = new DemoSDK(new Dictionary<string, object?>
            {
                ["feature"] = new Dictionary<string, object?>
                {
                    ["test"] = new Dictionary<string, object?> { ["active"] = true },
                },
                ["extend"] = new List<object?> { probe },
            });
            try
            {
                client.Cat().Load(new Dictionary<string, object?> { ["id"] = "nope" });
            }
            catch (Exception)
            {
            }
            Console.WriteLine("hook-probe: " + kind + " " + probe.Fired + " " + probe.Done);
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
    if ("refuse" == kind) ctx->out.pointError = ctx->makeError("probe_refused", "hook-probe refused");
  }
  void preRequest(CtxPtr ctx) override {
    if ("hook" == kind) throw std::runtime_error("hook-probe raised");
  }
  void preUnexpected(CtxPtr ctx) override { fired++; }
  void preDone(CtxPtr ctx) override { done++; }
};

int main() {
  for (const std::string kind : { "load", "hook", "refuse" }) {
    auto client = std::make_shared<DemoSDK>(vmap({{"feature", vmap({{"test", vmap({{"active", Value(true)}})}})}}));
    auto probe = std::make_shared<Probe>(kind);
    client->getRootCtx()->utility->featureAdd(client->getRootCtx(), probe);
    try {
      client->cat()->load(vmap({{"id", Value(std::string("nope"))}}), vmap());
    }
    catch (...) {
    }
    std::cout << "hook-probe: " << kind << " " << probe->fired << " " << probe->done << std::endl;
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


// The kinds each probe can drive: a hook in these targets has no way to throw.
const NO_THROW = ['swift', 'rust', 'c', 'zig']

function hookKinds(target: string): string[] {
  return NO_THROW.includes(target) ? HOOK_KINDS.filter((k) => 'hook' !== k) : HOOK_KINDS
}


export {
  HOOK_KINDS,
  hookKinds,
  HOOK_PROBES,
  hookCounts,
}
