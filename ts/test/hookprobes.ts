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


// The targets whose operation catch path fires PreUnexpected beside makeError,
// and go, which fires it in makeError alone. The rest fire it in makeError
// alone too: an error raised outside it is routed into it.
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
}


export {
  HOOK_KINDS,
  HOOK_PROBES,
  hookCounts,
}
