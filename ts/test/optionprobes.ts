// Each probe prints `option-probe: strict <refused|accepted> <named|unnamed>`
// for a misspelled retry option, `option-probe: callback ...` the same for a
// function under a misspelled debug option, and `option-probe: default <on|off>`
// for the log feature the model switches on.
const OPTION_MODEL = `
main: kit: feature: log: config: options: active: true
`

const OPTION_FEATURES = ['test', 'log', 'retry', 'debug']

const OPTION_EXPECT = { strict: 'refused named', callback: 'refused named', default: 'on' }

// These struct ports print a rejected map without its function values, so
// the refusal of a misspelled callback key cannot name it until upstream does.
const CALLBACK_UNNAMED = ['ts', 'js', 'go', 'py', 'csharp', 'rust']

function optionExpect(target: string): Record<string, string> {
  return CALLBACK_UNNAMED.includes(target) ?
    { ...OPTION_EXPECT, callback: 'refused unnamed' } : OPTION_EXPECT
}

function optionOutcomes(out: string): Record<string, string> {
  const found: Record<string, string> = {}
  for (const m of out.matchAll(/option-probe: (strict|callback|default) ([a-z]+(?: [a-z]+)?)/g)) {
    found[m[1]] = m[2]
  }
  return found
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

try {
  SDK.test(null, { feature: { retry: { active: true, retires: 5 } } })
  console.log('option-probe: strict accepted unnamed')
}
catch (e) {
  console.log('option-probe: strict refused ' +
    (String(e.message).includes('retires') ? 'named' : 'unnamed'))
}

try {
  SDK.test(null, { feature: { debug: { active: true, onEnrty: () => {} } } })
  console.log('option-probe: callback accepted unnamed')
}
catch (e) {
  console.log('option-probe: callback refused ' +
    (String(e.message).includes('onEnrty') ? 'named' : 'unnamed'))
}

const client = SDK.test()
console.log('option-probe: default ' +
  (client._features.some((f) => 'log' === f.name) ? 'on' : 'off'))
`


const GO_PROBE = String.raw`package sdktest

import (
	"fmt"
	"strings"
	"testing"

	sdk "GOMODULE"
)

func TestOptionProbe(t *testing.T) {
	_, err := sdk.NewDemoSDK(map[string]any{"feature": map[string]any{
		"test":  map[string]any{"active": true},
		"retry": map[string]any{"active": true, "retires": 5},
	}})
	if nil == err {
		fmt.Println("option-probe: strict accepted unnamed")
	} else if strings.Contains(err.Error(), "retires") {
		fmt.Println("option-probe: strict refused named")
	} else {
		fmt.Println("option-probe: strict refused unnamed")
	}

	_, err = sdk.NewDemoSDK(map[string]any{"feature": map[string]any{
		"test":  map[string]any{"active": true},
		"debug": map[string]any{"active": true, "onEnrty": func(e map[string]any) {}},
	}})
	if nil == err {
		fmt.Println("option-probe: callback accepted unnamed")
	} else if strings.Contains(err.Error(), "onEnrty") {
		fmt.Println("option-probe: callback refused named")
	} else {
		fmt.Println("option-probe: callback refused unnamed")
	}

	on := "off"
	for _, f := range sdk.TestSDK(nil, nil).Features {
		if "log" == f.GetName() {
			on = "on"
		}
	}
	fmt.Println("option-probe: default " + on)
}
`


const PY_PROBE = String.raw`
from demo_sdk import DemoSDK

try:
    DemoSDK.test(None, {"feature": {"retry": {"active": True, "retires": 5}}})
    print("option-probe: strict accepted unnamed")
except Exception as e:
    print("option-probe: strict refused " + ("named" if "retires" in str(e) else "unnamed"))

try:
    DemoSDK.test(None, {"feature": {"debug": {"active": True, "onEnrty": lambda e: None}}})
    print("option-probe: callback accepted unnamed")
except Exception as e:
    print("option-probe: callback refused " + ("named" if "onEnrty" in str(e) else "unnamed"))

client = DemoSDK.test(None, None)
on = any("log" == getattr(f, "name", None) for f in client.features)
print("option-probe: default " + ("on" if on else "off"))
`


const RB_PROBE = String.raw`
require_relative 'Demo_sdk'

begin
  DemoSDK.test(nil, { "feature" => { "retry" => { "active" => true, "retires" => 5 } } })
  puts "option-probe: strict accepted unnamed"
rescue StandardError => e
  puts "option-probe: strict refused #{e.message.include?('retires') ? 'named' : 'unnamed'}"
end

begin
  DemoSDK.test(nil, { "feature" => { "debug" => { "active" => true, "onEnrty" => ->(_e) {} } } })
  puts "option-probe: callback accepted unnamed"
rescue StandardError => e
  puts "option-probe: callback refused #{e.message.include?('onEnrty') ? 'named' : 'unnamed'}"
end

client = DemoSDK.test(nil, nil)
puts "option-probe: default #{client.features.any? { |f| f.name == 'log' } ? 'on' : 'off'}"
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

try {
    DemoSDK::test(null, ['feature' => ['retry' => ['active' => true, 'retires' => 5]]]);
    echo "option-probe: strict accepted unnamed\n";
} catch (\Throwable $e) {
    echo 'option-probe: strict refused ' .
        (str_contains($e->getMessage(), 'retires') ? 'named' : 'unnamed') . "\n";
}

try {
    DemoSDK::test(null, ['feature' => ['debug' => ['active' => true, 'onEnrty' => function ($e) {}]]]);
    echo "option-probe: callback accepted unnamed\n";
} catch (\Throwable $e) {
    echo 'option-probe: callback refused ' .
        (str_contains($e->getMessage(), 'onEnrty') ? 'named' : 'unnamed') . "\n";
}

$on = 'off';
foreach (DemoSDK::test(null, null)->features as $f) {
    if ('log' === $f->name) {
        $on = 'on';
    }
}
echo 'option-probe: default ' . $on . "\n";
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use DemoSDK;

if (eval { DemoSDK->test(undef, { feature => { retry => { active => 1, retires => 5 } } }); 1 }) {
  print "option-probe: strict accepted unnamed\n";
}
else {
  my $e = $@;
  my $msg = (ref $e && eval { $e->can('message') }) ? $e->message : "$e";
  print 'option-probe: strict refused ' . ($msg =~ /retires/ ? 'named' : 'unnamed') . "\n";
}

if (eval { DemoSDK->test(undef, { feature => { debug => { active => 1, onEnrty => sub { } } } }); 1 }) {
  print "option-probe: callback accepted unnamed\n";
}
else {
  my $e = $@;
  my $msg = (ref $e && eval { $e->can('message') }) ? $e->message : "$e";
  print 'option-probe: callback refused ' . ($msg =~ /onEnrty/ ? 'named' : 'unnamed') . "\n";
}

my $client = DemoSDK->test(undef, undef);
my $on = grep { 'log' eq ($_->{name} // '') } @{ $client->{features} };
print 'option-probe: default ' . ($on ? 'on' : 'off') . "\n";
`


const LUA_PROBE = String.raw`
local sdk = require("demo_sdk")

local ok, err = pcall(function()
  return sdk.test(nil, { feature = { retry = { active = true, retires = 5 } } })
end)
if ok then
  print("option-probe: strict accepted unnamed")
else
  local msg = type(err) == "table" and tostring(err.msg or err.message) or tostring(err)
  print("option-probe: strict refused " .. (string.find(msg, "retires", 1, true) and "named" or "unnamed"))
end

local cok, cerr = pcall(function()
  return sdk.test(nil, { feature = { debug = { active = true, onEnrty = function(_e) end } } })
end)
if cok then
  print("option-probe: callback accepted unnamed")
else
  local msg = type(cerr) == "table" and tostring(cerr.msg or cerr.message) or tostring(cerr)
  print("option-probe: callback refused " .. (string.find(msg, "onEnrty", 1, true) and "named" or "unnamed"))
end

local on = "off"
for _, f in ipairs(sdk.test(nil, nil).features) do
  if f.name == "log" then on = "on" end
end
print("option-probe: default " .. on)
`


const JAVA_PROBE = String.raw`
import java.util.*;
import voxgig.demosdk.core.*;

public class OptionProbe {
  public static void main(String[] args) {
    Map<String, Object> retry = new LinkedHashMap<>();
    retry.put("active", true);
    retry.put("retires", 5);
    Map<String, Object> feature = new LinkedHashMap<>();
    feature.put("retry", retry);
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("feature", feature);
    try {
      DemoSDK.testSDK(null, opts);
      System.out.println("option-probe: strict accepted unnamed");
    }
    catch (RuntimeException e) {
      System.out.println("option-probe: strict refused " +
          (String.valueOf(e.getMessage()).contains("retires") ? "named" : "unnamed"));
    }

    Map<String, Object> debug = new LinkedHashMap<>();
    debug.put("active", true);
    debug.put("onEnrty", (java.util.function.Consumer<Object>) e -> { });
    Map<String, Object> cfeature = new LinkedHashMap<>();
    cfeature.put("debug", debug);
    Map<String, Object> copts = new LinkedHashMap<>();
    copts.put("feature", cfeature);
    try {
      DemoSDK.testSDK(null, copts);
      System.out.println("option-probe: callback accepted unnamed");
    }
    catch (RuntimeException e) {
      System.out.println("option-probe: callback refused " +
          (String.valueOf(e.getMessage()).contains("onEnrty") ? "named" : "unnamed"));
    }

    String on = "off";
    for (Feature f : DemoSDK.testSDK(null, null).features) {
      if ("log".equals(f.getName())) on = "on";
    }
    System.out.println("option-probe: default " + on);
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK

class OptionProbe {
  @Test
  fun optionProbe() {
    val opts = linkedMapOf<String, Any?>("feature" to linkedMapOf<String, Any?>(
      "retry" to linkedMapOf<String, Any?>("active" to true, "retires" to 5)))
    try {
      DemoSDK.testSDK(null, opts)
      println("option-probe: strict accepted unnamed")
    } catch (e: Exception) {
      println("option-probe: strict refused " +
        (if ((e.message ?: "").contains("retires")) "named" else "unnamed"))
    }

    val onEnrty: (Any?) -> Unit = { }
    val copts = linkedMapOf<String, Any?>("feature" to linkedMapOf<String, Any?>(
      "debug" to linkedMapOf<String, Any?>("active" to true, "onEnrty" to onEnrty)))
    try {
      DemoSDK.testSDK(null, copts)
      println("option-probe: callback accepted unnamed")
    } catch (e: Exception) {
      println("option-probe: callback refused " +
        (if ((e.message ?: "").contains("onEnrty")) "named" else "unnamed"))
    }

    val on = DemoSDK.testSDK(null, null).features.any { "log" == it.name }
    println("option-probe: default " + (if (on) "on" else "off"))
  }
}
`


const SCALA_PROBE = String.raw`
import java.util.LinkedHashMap
import voxgig.demosdk.core.DemoSDK

object OptionProbeMain {
  def main(args: Array[String]): Unit = {
    val retry = new LinkedHashMap[String, Object]()
    retry.put("active", java.lang.Boolean.TRUE)
    retry.put("retires", Integer.valueOf(5))
    val feature = new LinkedHashMap[String, Object]()
    feature.put("retry", retry)
    val opts = new LinkedHashMap[String, Object]()
    opts.put("feature", feature)
    try {
      DemoSDK.testSDK(null, opts)
      println("option-probe: strict accepted unnamed")
    }
    catch {
      case e: RuntimeException =>
        println("option-probe: strict refused " +
          (if (String.valueOf(e.getMessage).contains("retires")) "named" else "unnamed"))
    }

    val onEnrty: Object => Unit = _ => ()
    val debug = new LinkedHashMap[String, Object]()
    debug.put("active", java.lang.Boolean.TRUE)
    debug.put("onEnrty", onEnrty)
    val cfeature = new LinkedHashMap[String, Object]()
    cfeature.put("debug", debug)
    val copts = new LinkedHashMap[String, Object]()
    copts.put("feature", cfeature)
    try {
      DemoSDK.testSDK(null, copts)
      println("option-probe: callback accepted unnamed")
    }
    catch {
      case e: RuntimeException =>
        println("option-probe: callback refused " +
          (if (String.valueOf(e.getMessage).contains("onEnrty")) "named" else "unnamed"))
    }

    var on = "off"
    DemoSDK.testSDK(null, null).features.forEach(f => if ("log" == f.getName()) on = "on")
    println("option-probe: default " + on)
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;

public static class OptionProbe
{
    public static void Main()
    {
        var opts = new Dictionary<string, object?>
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["retry"] = new Dictionary<string, object?> { ["active"] = true, ["retires"] = 5 },
            },
        };
        try
        {
            DemoSDK.TestSDK(null, opts);
            Console.WriteLine("option-probe: strict accepted unnamed");
        }
        catch (Exception e)
        {
            Console.WriteLine("option-probe: strict refused " +
                (e.Message.Contains("retires") ? "named" : "unnamed"));
        }

        var copts = new Dictionary<string, object?>
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["debug"] = new Dictionary<string, object?>
                {
                    ["active"] = true,
                    ["onEnrty"] = (Action<Dictionary<string, object?>>)(e => { }),
                },
            },
        };
        try
        {
            DemoSDK.TestSDK(null, copts);
            Console.WriteLine("option-probe: callback accepted unnamed");
        }
        catch (Exception e)
        {
            Console.WriteLine("option-probe: callback refused " +
                (e.Message.Contains("onEnrty") ? "named" : "unnamed"));
        }

        var on = DemoSDK.TestSDK(null, null).Features.Any(f => "log" == f.Name);
        Console.WriteLine("option-probe: default " + (on ? "on" : "off"));
    }
}
`


// A refusal traps in swift, so its probe asks the generated option spec.
const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

final class OptionProbeTest: XCTestCase {
  func testOptionProbe() throws {
    let retry = VMap()
    retry.entries["active"] = .bool(true)
    retry.entries["retires"] = .int(5)
    let feature = VMap()
    feature.entries["retry"] = .map(retry)
    let opts = VMap()
    opts.entries["feature"] = .map(feature)
    let inj = Injection(val: .noval, parent: .noval)
    inj.errs = VList()
    _ = try? validate(.map(opts), SdkSchema.optspec, inj)
    let text = inj.errs.items.map { $0.asString ?? stringify($0) }.joined(separator: " | ")
    print("option-probe: strict " + (inj.errs.items.isEmpty ? "accepted unnamed" :
      ("refused " + (text.contains("retires") ? "named" : "unnamed"))))

    let onEnrty: (VMap) -> Void = { _ in }
    let debug = VMap()
    debug.entries["active"] = .bool(true)
    debug.entries["onEnrty"] = .nat(onEnrty)
    let cfeature = VMap()
    cfeature.entries["debug"] = .map(debug)
    let copts = VMap()
    copts.entries["feature"] = .map(cfeature)
    let cinj = Injection(val: .noval, parent: .noval)
    cinj.errs = VList()
    _ = try? validate(.map(copts), SdkSchema.optspec, cinj)
    let ctext = cinj.errs.items.map { $0.asString ?? stringify($0) }.joined(separator: " | ")
    print("option-probe: callback " + (cinj.errs.items.isEmpty ? "accepted unnamed" :
      ("refused " + (ctext.contains("onEnrty") ? "named" : "unnamed"))))

    let on = DemoSDK.testSDK(nil, nil).features.contains { $0.name == "log" }
    print("option-probe: default " + (on ? "on" : "off"))
  }
}
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.OptionProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  test "option probe" do
    opts = S.jm(["feature", S.jm(["retry", S.jm(["active", true, "retires", 5])])])

    try do
      Demo.test(nil, opts)
      IO.puts("option-probe: strict accepted unnamed")
    rescue
      e ->
        named = if String.contains?(Exception.message(e), "retires"), do: "named", else: "unnamed"
        IO.puts("option-probe: strict refused #{named}")
    end

    copts = S.jm(["feature", S.jm(["debug", S.jm(["active", true, "onEnrty", fn _e -> nil end])])])

    try do
      Demo.test(nil, copts)
      IO.puts("option-probe: callback accepted unnamed")
    rescue
      e ->
        named = if String.contains?(Exception.message(e), "onEnrty"), do: "named", else: "unnamed"
        IO.puts("option-probe: callback refused #{named}")
    end

    features = S.getprop(Demo.test(nil, nil), "features") || []
    on = Enum.any?(features, fn f -> S.getprop(f, "name") == "log" end)
    IO.puts("option-probe: default #{if on, do: "on", else: "off"}")
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[voxgig.struct :as vs])

(try
  (api/test-sdk nil (vs/jm "feature" (vs/jm "retry" (vs/jm "active" true "retires" 5))))
  (println "option-probe: strict accepted unnamed")
  (catch Throwable e
    (println (str "option-probe: strict refused "
                  (if (.contains (str (.getMessage e)) "retires") "named" "unnamed")))))

(try
  (api/test-sdk nil (vs/jm "feature" (vs/jm "debug" (vs/jm "active" true "onEnrty" (fn [_] nil)))))
  (println "option-probe: callback accepted unnamed")
  (catch Throwable e
    (println (str "option-probe: callback refused "
                  (if (.contains (str (.getMessage e)) "onEnrty") "named" "unnamed")))))

(let [on (some #(= "log" (:name (deref %))) (deref (:features (api/test-sdk nil nil))))]
  (println (str "option-probe: default " (if on "on" "off"))))
`


const RUST_PROBE = String.raw`
use demo_sdk::core::helpers::{jo, vfn};
use demo_sdk::{test_sdk, DemoSDK, Value};

#[test]
fn option_probe() {
    let opts = jo(vec![("feature", jo(vec![
        ("test", jo(vec![("active", Value::Bool(true))])),
        ("retry", jo(vec![("active", Value::Bool(true)), ("retires", Value::Num(5.0))])),
    ]))]);
    match DemoSDK::new(opts) {
        Ok(_) => println!("option-probe: strict accepted unnamed"),
        Err(e) => println!("option-probe: strict refused {}",
            if e.msg.contains("retires") { "named" } else { "unnamed" }),
    }

    let copts = jo(vec![("feature", jo(vec![
        ("test", jo(vec![("active", Value::Bool(true))])),
        ("debug", jo(vec![("active", Value::Bool(true)), ("onEnrty", vfn(|_| Value::Noval))])),
    ]))]);
    match DemoSDK::new(copts) {
        Ok(_) => println!("option-probe: callback accepted unnamed"),
        Err(e) => println!("option-probe: callback refused {}",
            if e.msg.contains("onEnrty") { "named" } else { "unnamed" }),
    }

    let client = test_sdk(Value::Noval, Value::Noval);
    let on = client.features.borrow().iter().any(|f| "log" == f.borrow().name());
    println!("option-probe: default {}", if on { "on" } else { "off" });
}
`


const C_PROBE = String.raw`
#include "sdk.h"
#include "api.h"
#include <stdio.h>
#include <string.h>

static voxgig_value* probe_fn(void* ud, voxgig_value* arg) {
  (void)ud;
  return arg;
}

int main(void) {
  PNError* err = NULL;
  DemoSDK* refused = demo_sdk_new(cmap(1, "feature", cmap(2,
    "test", cmap(1, "active", v_bool(true)),
    "retry", cmap(2, "active", v_bool(true), "retires", v_num(5)))), &err);
  if (refused) printf("option-probe: strict accepted unnamed\n");
  else printf("option-probe: strict refused %s\n",
    err && err->msg && strstr(err->msg, "retires") ? "named" : "unnamed");

  PNError* cerr = NULL;
  DemoSDK* crefused = demo_sdk_new(cmap(1, "feature", cmap(2,
    "test", cmap(1, "active", v_bool(true)),
    "debug", cmap(2, "active", v_bool(true), "onEnrty", vfn(probe_fn, NULL)))), &cerr);
  if (crefused) printf("option-probe: callback accepted unnamed\n");
  else printf("option-probe: callback refused %s\n",
    cerr && cerr->msg && strstr(cerr->msg, "onEnrty") ? "named" : "unnamed");

  DemoSDK* client = test_sdk(NULL, NULL);
  int on = 0;
  for (size_t i = 0; i < client->features_len; i++) {
    Feature* f = client->features[i];
    if (0 == strcmp("log", f->vt->name(f))) on = 1;
  }
  printf("option-probe: default %s\n", on ? "on" : "off");
  return 0;
}
`


const CPP_PROBE = String.raw`
#include <iostream>
#include <string>

#include "harness.hpp"

using namespace sdk;

int main() {
  Value opts = vmap({{"feature", vmap({{"retry", vmap({{"active", Value(true)},
    {"retires", Value(5)}})}})}});
  try {
    DemoSDK::testSDK(Value::undef(), opts);
    std::cout << "option-probe: strict accepted unnamed" << std::endl;
  }
  catch (const SdkErrorPtr& e) {
    std::cout << "option-probe: strict refused "
              << (std::string::npos != e->msg.find("retires") ? "named" : "unnamed") << std::endl;
  }

  vs::Injector onEnrty = [](vs::Injection&, const Value&, const std::string&, const Value&) {
    return Value::undef();
  };
  Value copts = vmap({{"feature", vmap({{"debug", vmap({{"active", Value(true)},
    {"onEnrty", Value(onEnrty)}})}})}});
  try {
    DemoSDK::testSDK(Value::undef(), copts);
    std::cout << "option-probe: callback accepted unnamed" << std::endl;
  }
  catch (const SdkErrorPtr& e) {
    std::cout << "option-probe: callback refused "
              << (std::string::npos != e->msg.find("onEnrty") ? "named" : "unnamed") << std::endl;
  }

  bool on = false;
  auto client = DemoSDK::testSDK(Value::undef(), Value::undef());
  for (const auto& f : client->features) {
    if ("log" == f->getName()) on = true;
  }
  std::cout << "option-probe: default " << (on ? "on" : "off") << std::endl;
  return 0;
}
`


const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const Value = sdk.Value;

var probe_ud: u8 = 0;

fn probeFn(_: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
    return arg;
}

test "option probe" {
    const opts = h.jo(&.{.{ "feature", h.jo(&.{
        .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
        .{ "retry", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "retires", h.vnum(5) } }) },
    }) }});
    switch (sdk.SDK.new(opts)) {
        .ok => std.debug.print("option-probe: strict accepted unnamed\n", .{}),
        .err => |e| std.debug.print("option-probe: strict refused {s}\n", .{
            if (null != std.mem.indexOf(u8, e.msg, "retires")) "named" else "unnamed",
        }),
    }

    const copts = h.jo(&.{.{ "feature", h.jo(&.{
        .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
        .{ "debug", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "onEnrty", h.callable(@ptrCast(&probe_ud), probeFn) } }) },
    }) }});
    switch (sdk.SDK.new(copts)) {
        .ok => std.debug.print("option-probe: callback accepted unnamed\n", .{}),
        .err => |e| std.debug.print("option-probe: callback refused {s}\n", .{
            if (null != std.mem.indexOf(u8, e.msg, "onEnrty")) "named" else "unnamed",
        }),
    }

    const client = sdk.test_sdk(Value{ .null = {} }, Value{ .null = {} });
    var on = false;
    for (client.features.items) |f| {
        if (std.mem.eql(u8, "log", f.name())) on = true;
    }
    std.debug.print("option-probe: default {s}\n", .{if (on) "on" else "off"});
}
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let () =
  let opts = jo [("feature", jo [("retry", jo [("active", Bool true); ("retires", Num 5.0)])])] in
  let has s = try ignore (Str.search_forward (Str.regexp_string "retires") s 0); true
    with Not_found -> false in
  (match Sdk_client.test_with Noval opts with
   | _ -> print_endline "option-probe: strict accepted unnamed"
   | exception Struct_error msg ->
     Printf.printf "option-probe: strict refused %s\n%!" (if has msg then "named" else "unnamed")
   | exception Sdk_error_exc e ->
     Printf.printf "option-probe: strict refused %s\n%!"
       (if has (Sdk_error.msg e) then "named" else "unnamed"));
  let copts = jo [("feature", jo [("debug", jo [("active", Bool true);
    ("onEnrty", vfunc1 (fun _ -> Noval))])])] in
  let chas s = try ignore (Str.search_forward (Str.regexp_string "onEnrty") s 0); true
    with Not_found -> false in
  (match Sdk_client.test_with Noval copts with
   | _ -> print_endline "option-probe: callback accepted unnamed"
   | exception Struct_error msg ->
     Printf.printf "option-probe: callback refused %s\n%!" (if chas msg then "named" else "unnamed")
   | exception Sdk_error_exc e ->
     Printf.printf "option-probe: callback refused %s\n%!"
       (if chas (Sdk_error.msg e) then "named" else "unnamed"));
  let client = Sdk_client.test_with Noval Noval in
  let on = List.exists (fun f -> f.f_name = "log") client.cl_features in
  Printf.printf "option-probe: default %s\n%!" (if on then "on" else "off")
`


const OPTION_PROBES: Record<string, string> = {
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
  OPTION_EXPECT,
  optionExpect,
  OPTION_FEATURES,
  OPTION_MODEL,
  OPTION_PROBES,
  optionOutcomes,
}
