// A live client with the cache feature and four `extend` stand-ins: `station`,
// on by option alone, whose `__after__` anchor is absent in live mode, takes its
// feature-order slot ahead of the transport; `own`, on by its flag alone, comes
// after; `mine`, on by its flag, with settings but no `active` in the options,
// follows; `idle`, off by both, is not installed and none of its hooks fire.
const EXTEND_EXPECT = 'station cache own mine | idle 0'

// Each probe prints `extend-probe: <feature names in order> | idle <count>`.
function extendOutcome(out: string): string | undefined {
  return /extend-probe: (.*)/.exec(out)?.[1]?.trim()
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

let idle = 0
const probe = (name, active, count) => ({
  name, active, _options: 'station' === name ? { __after__: 'test' } : {},
  init() { if (count) idle++ },
  PostConstruct() { if (count) idle++ },
})
const client = new SDK({
  base: 'http://extend.test',
  feature: { cache: { active: true }, station: { active: true }, mine: { endpoint: '/events' } },
  extend: [probe('station', false), probe('own', true), probe('mine', true), probe('idle', false, true)],
})
console.log('extend-probe: ' + client._features.map((f) => f.name).join(' ') + ' | idle ' + idle)
`


const GO_PROBE = String.raw`package sdktest

import (
	"fmt"
	"strings"
	"testing"

	sdk "GOMODULE"
)

type extendProbe struct {
	sdk.BaseFeature
	seen *int
}

func (f *extendProbe) Init(ctx *sdk.Context, options map[string]any) {
	if f.seen != nil {
		*f.seen++
	}
}

func (f *extendProbe) PostConstruct(ctx *sdk.Context) {
	if f.seen != nil {
		*f.seen++
	}
}

func newExtendProbe(name string, active bool, seen *int) *extendProbe {
	f := &extendProbe{BaseFeature: *sdk.NewBaseFeature(), seen: seen}
	f.Name = name
	f.Active = active
	return f
}

func TestExtendProbe(t *testing.T) {
	idle := 0
	client, err := sdk.NewDemoSDK(map[string]any{
		"base": "http://extend.test",
		"feature": map[string]any{
			"cache":   map[string]any{"active": true},
			"station": map[string]any{"active": true},
			"mine":    map[string]any{"endpoint": "/events"},
		},
		"extend": []any{
			newExtendProbe("station", false, nil),
			newExtendProbe("own", true, nil),
			newExtendProbe("mine", true, nil),
			newExtendProbe("idle", false, &idle),
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, f := range client.Features {
		names = append(names, f.GetName())
	}
	fmt.Printf("extend-probe: %s | idle %d\n", strings.Join(names, " "), idle)
}
`


const PY_PROBE = String.raw`
from demo_sdk import DemoSDK

idle = [0]


class Probe:
    def __init__(self, name, active, count=False):
        self.name = name
        self.active = active
        self.count = count

    def get_name(self):
        return self.name

    def init(self, ctx, options):
        if self.count:
            idle[0] += 1

    def PostConstruct(self, ctx):
        if self.count:
            idle[0] += 1


client = DemoSDK({
    'base': 'http://extend.test',
    'feature': {'cache': {'active': True}, 'station': {'active': True},
                'mine': {'endpoint': '/events'}},
    'extend': [Probe('station', False), Probe('own', True), Probe('mine', True),
               Probe('idle', False, True)],
})
print('extend-probe: %s | idle %d' % (' '.join(
    f.get_name() if hasattr(f, 'get_name') else f.name for f in client.features), idle[0]))
`


const RB_PROBE = String.raw`
require_relative 'Demo_sdk'

$idle = 0

class ExtendProbe
  def initialize(name, active, count = false)
    @name = name
    @active = active
    @count = count
  end

  def get_name
    @name
  end

  def get_active
    @active
  end

  def init(_ctx, _options)
    $idle += 1 if @count
  end

  def PostConstruct(_ctx)
    $idle += 1 if @count
  end
end

client = DemoSDK.new({
  'base' => 'http://extend.test',
  'feature' => { 'cache' => { 'active' => true }, 'station' => { 'active' => true },
                 'mine' => { 'endpoint' => '/events' } },
  'extend' => [ExtendProbe.new('station', false), ExtendProbe.new('own', true),
               ExtendProbe.new('mine', true), ExtendProbe.new('idle', false, true)],
})
puts "extend-probe: #{client.features.map(&:get_name).join(' ')} | idle #{$idle}"
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

$GLOBALS['idle'] = 0;

class ExtendProbe
{
    public function __construct(public string $name, private bool $active, private bool $count = false)
    {
    }

    public function get_name(): string
    {
        return $this->name;
    }

    public function get_active(): bool
    {
        return $this->active;
    }

    public function init($ctx, $options): void
    {
        if ($this->count) {
            $GLOBALS['idle']++;
        }
    }

    public function PostConstruct($ctx): void
    {
        if ($this->count) {
            $GLOBALS['idle']++;
        }
    }
}

$client = new DemoSDK([
    'base' => 'http://extend.test',
    'feature' => ['cache' => ['active' => true], 'station' => ['active' => true],
                  'mine' => ['endpoint' => '/events']],
    'extend' => [new ExtendProbe('station', false), new ExtendProbe('own', true),
                 new ExtendProbe('mine', true), new ExtendProbe('idle', false, true)],
]);
$names = array_map(fn ($f) => $f->get_name(), $client->features);
echo 'extend-probe: ' . implode(' ', $names) . ' | idle ' . $GLOBALS['idle'] . "\n";
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use DemoSDK;

my $idle = 0;

package ExtendProbe;

sub new {
  my ($class, $name, $active, $count) = @_;
  return bless { name => $name, active => $active, count => $count }, $class;
}
sub get_name { $_[0]->{name} }
sub get_active { $_[0]->{active} }
sub init { my ($self) = @_; $idle++ if $self->{count}; return }
sub PostConstruct { my ($self) = @_; $idle++ if $self->{count}; return }

package main;

my $client = DemoSDK->new({
  base => 'http://extend.test',
  feature => { cache => { active => 1 }, station => { active => 1 },
               mine => { endpoint => '/events' } },
  extend => [ExtendProbe->new('station', 0, 0), ExtendProbe->new('own', 1, 0),
             ExtendProbe->new('mine', 1, 0), ExtendProbe->new('idle', 0, 1)],
});
print 'extend-probe: ' . join(' ', map { $_->get_name } @{ $client->{features} })
  . ' | idle ' . $idle . "\n";
`


const LUA_PROBE = String.raw`
local sdk = require("demo_sdk")

local idle = 0

local function probe(name, active, count)
  local f = { name = name, active = active }
  function f:get_name() return self.name end
  function f:get_active() return self.active end
  function f:init(_ctx, _options) if count then idle = idle + 1 end end
  function f:PostConstruct(_ctx) if count then idle = idle + 1 end end
  return f
end

local client = sdk.new({
  base = "http://extend.test",
  feature = { cache = { active = true }, station = { active = true }, mine = { endpoint = "/events" } },
  extend = { probe("station", false), probe("own", true), probe("mine", true), probe("idle", false, true) },
})
local names = {}
for _, f in ipairs(client.features) do
  table.insert(names, f:get_name())
end
print("extend-probe: " .. table.concat(names, " ") .. " | idle " .. idle)
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.ExtendProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  defp probe(name, active, count) do
    S.jm([
      "name", name, "version", "0.0.1", "active", active, "options", S.jm([]),
      "init", fn _ctx, _opts -> if count, do: Process.put(:extend_idle, Process.get(:extend_idle) + 1) end,
      "PostConstruct", fn _ctx -> if count, do: Process.put(:extend_idle, Process.get(:extend_idle) + 1) end
    ])
  end

  test "extend probe" do
    Process.put(:extend_idle, 0)

    client =
      Demo.new(
        S.jm([
          "base", "http://extend.test",
          "feature", S.jm(["cache", S.jm(["active", true]), "station", S.jm(["active", true]),
                           "mine", S.jm(["endpoint", "/events"])]),
          "extend", S.jt([probe("station", false, false), probe("own", true, false),
                          probe("mine", true, false), probe("idle", false, true)])
        ])
      )

    names = Enum.map(S.getprop(client, "features"), &S.getprop(&1, "name"))
    IO.puts("extend-probe: #{Enum.join(names, " ")} | idle #{Process.get(:extend_idle)}")
  end
end
`


const JAVA_PROBE = String.raw`
import java.util.*;
import voxgig.demosdk.core.*;
import voxgig.demosdk.feature.BaseFeature;

public class ExtendProbe {
  static int idle = 0;

  public static final class Probe extends BaseFeature {
    final boolean count;

    Probe(String name, boolean active, boolean count) {
      super(name, "0.0.1", active);
      this.count = count;
    }

    @Override
    public void init(Context ctx, Map<String, Object> options) {
      if (count) idle++;
    }

    @Override
    public void postConstruct(Context ctx) {
      if (count) idle++;
    }
  }

  public static void main(String[] args) {
    Map<String, Object> feature = new LinkedHashMap<>();
    feature.put("cache", new LinkedHashMap<>(Map.of("active", true)));
    feature.put("station", new LinkedHashMap<>(Map.of("active", true)));
    feature.put("mine", new LinkedHashMap<>(Map.of("endpoint", "/events")));
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("base", "http://extend.test");
    opts.put("feature", feature);
    opts.put("extend", new ArrayList<Object>(List.of(
        new Probe("station", false, false), new Probe("own", true, false),
        new Probe("mine", true, false), new Probe("idle", false, true))));
    DemoSDK client = new DemoSDK(opts);
    StringJoiner names = new StringJoiner(" ");
    for (Feature f : client.features) names.add(f.getName());
    System.out.println("extend-probe: " + names + " | idle " + idle);
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.Context
import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.feature.BaseFeature

class ExtendProbe {
  var idle = 0

  inner class Probe(name: String, active: Boolean, val count: Boolean) : BaseFeature(name, "0.0.1", active) {
    override fun init(ctx: Context, options: MutableMap<String, Any?>) {
      if (count) idle++
    }

    override fun postConstruct(ctx: Context) {
      if (count) idle++
    }
  }

  @Test
  fun extendProbe() {
    val client = DemoSDK(linkedMapOf<String, Any?>(
      "base" to "http://extend.test",
      "feature" to linkedMapOf<String, Any?>(
        "cache" to linkedMapOf<String, Any?>("active" to true),
        "station" to linkedMapOf<String, Any?>("active" to true),
        "mine" to linkedMapOf<String, Any?>("endpoint" to "/events"),
      ),
      "extend" to mutableListOf<Any?>(Probe("station", false, false), Probe("own", true, false),
        Probe("mine", true, false), Probe("idle", false, true)),
    ))
    println("extend-probe: " + client.features.joinToString(" ") { it.name } + " | idle " + idle)
  }
}
`


const SCALA_PROBE = String.raw`
import java.util.{ArrayList, LinkedHashMap, Map => JMap}
import voxgig.demosdk.core.{Context, DemoSDK}
import voxgig.demosdk.feature.BaseFeature

object ExtendProbeMain {
  var idle = 0

  final class Probe(name: String, active: Boolean, count: Boolean) extends BaseFeature(name, "0.0.1", active) {
    override def init(ctx: Context, options: JMap[String, Object]): Unit = if (count) idle += 1
    override def postConstruct(ctx: Context): Unit = if (count) idle += 1
  }

  private def on(): LinkedHashMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    m.put("active", java.lang.Boolean.TRUE)
    m
  }

  def main(args: Array[String]): Unit = {
    val feature = new LinkedHashMap[String, Object]()
    feature.put("cache", on())
    feature.put("station", on())
    val mine = new LinkedHashMap[String, Object]()
    mine.put("endpoint", "/events")
    feature.put("mine", mine)
    val extend = new ArrayList[Object]()
    extend.add(new Probe("station", false, false))
    extend.add(new Probe("own", true, false))
    extend.add(new Probe("mine", true, false))
    extend.add(new Probe("idle", false, true))
    val opts = new LinkedHashMap[String, Object]()
    opts.put("base", "http://extend.test")
    opts.put("feature", feature)
    opts.put("extend", extend)
    val client = new DemoSDK(opts)
    val names = new StringBuilder()
    val it = client.features.iterator()
    while (it.hasNext) {
      if (names.nonEmpty) names.append(' ')
      names.append(it.next().getName())
    }
    println("extend-probe: " + names + " | idle " + idle)
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;
using DemoSdk.Feature;

public static class ExtendProbe
{
    public static int Idle = 0;

    private sealed class Probe : BaseFeature
    {
        private readonly bool _count;

        public Probe(string name, bool active, bool count)
        {
            Name = name;
            Version = "0.0.1";
            Active = active;
            _count = count;
        }

        public override void Init(Context ctx, Dictionary<string, object?> options)
        {
            if (_count) Idle++;
        }

        public override void PostConstruct(Context ctx)
        {
            if (_count) Idle++;
        }
    }

    public static void Main()
    {
        var client = new DemoSDK(new Dictionary<string, object?>
        {
            ["base"] = "http://extend.test",
            ["feature"] = new Dictionary<string, object?>
            {
                ["cache"] = new Dictionary<string, object?> { ["active"] = true },
                ["station"] = new Dictionary<string, object?> { ["active"] = true },
                ["mine"] = new Dictionary<string, object?> { ["endpoint"] = "/events" },
            },
            ["extend"] = new List<object?>
            {
                new Probe("station", false, false), new Probe("own", true, false),
                new Probe("mine", true, false), new Probe("idle", false, true),
            },
        });
        Console.WriteLine("extend-probe: " + string.Join(" ", client.Features.Select(f => f.GetName())) +
            " | idle " + Idle);
    }
}
`


const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

final class ExtendProbeTest: XCTestCase {
  final class Counter { var idle = 0 }

  final class Probe: BaseFeature {
    let counter: Counter?

    init(_ name: String, _ active: Bool, _ counter: Counter? = nil) {
      self.counter = counter
      super.init()
      self.name = name
      self.active = active
    }

    override func initFeature(_ ctx: Context, _ options: VMap) { counter?.idle += 1 }
    override func postConstruct(_ ctx: Context) { counter?.idle += 1 }
  }

  func testExtendProbe() throws {
    let counter = Counter()
    let opts = vm(
      ("base", .string("http://extend.test")),
      ("feature", .map(vm(("cache", .map(vm(("active", .bool(true))))),
                         ("station", .map(vm(("active", .bool(true))))),
                         ("mine", .map(vm(("endpoint", .string("/events")))))))),
      ("extend", .list(VList([
        .nat(Probe("station", false)), .nat(Probe("own", true)), .nat(Probe("mine", true)),
        .nat(Probe("idle", false, counter)),
      ]))))
    let client = try DemoSDK(opts)
    print("extend-probe: " + client.features.map { $0.getName() }.joined(separator: " ") +
      " | idle \(counter.idle)")
  }
}
`


const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const Value = sdk.Value;

var idle: usize = 0;

const Probe = struct {
    name: []const u8,
    active: bool,
    count: bool,

    fn make(name: []const u8, active: bool, count: bool) sdk.Feature {
        const self = h.A().create(Probe) catch unreachable;
        self.* = .{ .name = name, .active = active, .count = count };
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }
    fn self_of(p: *anyopaque) *Probe {
        return @ptrCast(@alignCast(p));
    }
    fn vname(p: *anyopaque) []const u8 {
        return self_of(p).name;
    }
    fn vactive(p: *anyopaque) bool {
        return self_of(p).active;
    }
    fn vaddopts(_: *anyopaque) Value {
        return Value{ .null = {} };
    }
    fn vinit(p: *anyopaque, _: *sdk.Context, _: Value) void {
        if (self_of(p).count) idle += 1;
    }
    fn vdispatch(p: *anyopaque, hook: []const u8, _: *sdk.Context) void {
        if (self_of(p).count and std.mem.eql(u8, hook, "PostConstruct")) idle += 1;
    }
    const vtable = sdk.Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

test "extend probe" {
    const opts = h.jo(&.{
        .{ "base", h.vstr("http://extend.test") },
        .{ "feature", h.jo(&.{
            .{ "cache", h.jo(&.{.{ "active", h.vbool(true) }}) },
            .{ "station", h.jo(&.{.{ "active", h.vbool(true) }}) },
            .{ "mine", h.jo(&.{.{ "endpoint", h.vstr("/events") }}) },
        }) },
    });
    const client = sdk.SDK.new_with(opts, &.{
        Probe.make("station", false, false), Probe.make("own", true, false),
        Probe.make("mine", true, false), Probe.make("idle", false, true),
    }).ok;
    std.debug.print("extend-probe:", .{});
    for (client.features.items) |f| std.debug.print(" {s}", .{f.name()});
    std.debug.print(" | idle {d}\n", .{idle});
}
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.client :as client] '[sdk.core :as core] '[voxgig.struct :as vs] '[clojure.string :as str])

(def idle (atom 0))

(defn probe [name active count]
  (atom {:name name :version "0.0.1" :active active
         "init" (fn [_ctx _opts] (when count (swap! idle inc)))
         "PostConstruct" (fn [_ctx] (when count (swap! idle inc)))}))

(let [sdk (client/make-sdk
           (vs/jm "base" "http://extend.test"
                  "feature" (vs/jm "cache" (vs/jm "active" true) "station" (vs/jm "active" true)
                                   "mine" (vs/jm "endpoint" "/events"))
                  "extend" (vs/jt (probe "station" false false) (probe "own" true false)
                                  (probe "mine" true false) (probe "idle" false true))))]
  (println (str "extend-probe: " (str/join " " (map core/feature-get-name @(:features sdk)))
                " | idle " @idle)))
(shutdown-agents)
`


const EXTEND_PROBES: Record<string, string> = {
  node: NODE_PROBE,
  go: GO_PROBE,
  py: PY_PROBE,
  rb: RB_PROBE,
  php: PHP_PROBE,
  perl: PERL_PROBE,
  lua: LUA_PROBE,
  elixir: ELIXIR_PROBE,
  clojure: CLOJURE_PROBE,
  java: JAVA_PROBE,
  kotlin: KOTLIN_PROBE,
  scala: SCALA_PROBE,
  csharp: CSHARP_PROBE,
  swift: SWIFT_PROBE,
  zig: ZIG_PROBE,
}


export {
  EXTEND_EXPECT,
  EXTEND_PROBES,
  extendOutcome,
}
