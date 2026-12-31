// The `tls` client option, live: each probe loads one cat per numbered case
// (TLS_BASE_<i>, TLS_PIN_<i>, TLS_CA_<i>) through a client built with
// `tls: { fingerprint, ca }`, and prints `tls-probe: <i> ok` or
// `tls-probe: <i> failed <reason>`, then `tls-probe: ran <n>`.

// Where `away` is set, the API redirects to another origin, whose certificate is
// one that only the platform's trust store holds, or the API's own.
type TlsCase = {
  base: 'local' | 'other', pin?: 'colon' | 'bare' | 'wrong' | 'malformed', ca?: boolean,
  away?: 'platform' | 'local', ok: boolean
}

// Right pins in both spellings, a wrong one, the authority, no trust at all, a
// pinned certificate for another name, a pin that is not hex, and other origins.
const TLS_CASES: TlsCase[] = [
  { base: 'local', pin: 'colon', ok: true },
  { base: 'local', pin: 'bare', ok: true },
  { base: 'local', pin: 'wrong', ok: false },
  { base: 'local', ca: true, ok: true },
  { base: 'local', ok: false },
  { base: 'other', pin: 'colon', ok: false },
  { base: 'local', pin: 'malformed', ok: false },
  { base: 'local', pin: 'colon', away: 'platform', ok: true },
  { base: 'local', ca: true, away: 'platform', ok: true },
  { base: 'local', pin: 'colon', away: 'local', ok: false },
  { base: 'local', ca: true, away: 'local', ok: false },
]

type TlsOutcome = { ok: boolean, why: string }

function tlsOutcomes(out: string): Record<number, TlsOutcome> {
  const found: Record<number, TlsOutcome> = {}
  for (const m of out.matchAll(/tls-probe: (\d+) (ok|failed)(.*)/g)) {
    found[Number(m[1])] = { ok: 'ok' === m[2], why: m[3].trim() }
  }
  return found
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

;(async () => {
  const n = Number(process.env.TLS_CASES)
  for (let i = 1; i <= n; i++) {
    const client = new SDK({
      base: process.env['TLS_BASE_' + i],
      tls: { fingerprint: process.env['TLS_PIN_' + i] || '', ca: process.env['TLS_CA_' + i] || '' },
    })
    try {
      await client.Cat().load({ id: 't' + i })
      console.log('tls-probe: ' + i + ' ok')
    }
    catch (e) {
      console.log('tls-probe: ' + i + ' failed ' + String(e && e.message).split('\\n')[0])
    }
  }
  console.log('tls-probe: ran ' + n)
})()
`


const GO_PROBE = String.raw`package sdktest

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"testing"

	sdk "GOMODULE"
)

func TestTlspinProbe(t *testing.T) {
	n, _ := strconv.Atoi(os.Getenv("TLS_CASES"))
	for i := 1; i <= n; i++ {
		at := strconv.Itoa(i)
		client, err := sdk.NewDemoSDK(map[string]any{
			"base": os.Getenv("TLS_BASE_" + at),
			"tls":  map[string]any{"fingerprint": os.Getenv("TLS_PIN_" + at), "ca": os.Getenv("TLS_CA_" + at)},
		})
		if nil == err {
			_, err = client.Cat(nil).Load(map[string]any{"id": "t" + at}, nil)
		}
		if nil == err {
			fmt.Println("tls-probe: " + at + " ok")
		} else {
			fmt.Println("tls-probe: " + at + " failed " + strings.SplitN(err.Error(), "\n", 2)[0])
		}
	}
	fmt.Println("tls-probe: ran " + strconv.Itoa(n))
}
`


const PY_PROBE = String.raw`
import os
from demo_sdk import DemoSDK

n = int(os.environ['TLS_CASES'])
for i in range(1, n + 1):
    at = str(i)
    client = DemoSDK({'base': os.environ['TLS_BASE_' + at],
                      'tls': {'fingerprint': os.environ.get('TLS_PIN_' + at, ''),
                              'ca': os.environ.get('TLS_CA_' + at, '')}})
    try:
        client.Cat(None).load({'id': 't' + at}, None)
        print('tls-probe: ' + at + ' ok')
    except Exception as e:
        print('tls-probe: ' + at + ' failed ' + str(getattr(e, 'msg', e)).split('\n')[0])
print('tls-probe: ran ' + str(n))
`


const RB_PROBE = String.raw`
require_relative 'Demo_sdk'

n = ENV['TLS_CASES'].to_i
(1..n).each do |i|
  client = DemoSDK.new({ 'base' => ENV["TLS_BASE_#{i}"],
    'tls' => { 'fingerprint' => ENV["TLS_PIN_#{i}"].to_s, 'ca' => ENV["TLS_CA_#{i}"].to_s } })
  begin
    client.Cat(nil).load({ 'id' => "t#{i}" }, nil)
    puts "tls-probe: #{i} ok"
  rescue StandardError => e
    puts "tls-probe: #{i} failed #{e.message.to_s.lines.first}"
  end
end
puts "tls-probe: ran #{n}"
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

$n = (int)getenv('TLS_CASES');
for ($i = 1; $i <= $n; $i++) {
    $client = new DemoSDK(['base' => getenv('TLS_BASE_' . $i),
        'tls' => ['fingerprint' => (string)getenv('TLS_PIN_' . $i), 'ca' => (string)getenv('TLS_CA_' . $i)]]);
    try {
        $client->Cat(null)->load(['id' => 't' . $i], null);
        echo "tls-probe: $i ok\n";
    } catch (\Throwable $e) {
        echo "tls-probe: $i failed " . strtok($e->getMessage(), "\n") . "\n";
    }
}
echo "tls-probe: ran $n\n";
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use DemoSDK;

my $n = $ENV{TLS_CASES};
for my $i (1 .. $n) {
  my $client = DemoSDK->new({ base => $ENV{"TLS_BASE_$i"},
    tls => { fingerprint => $ENV{"TLS_PIN_$i"} // '', ca => $ENV{"TLS_CA_$i"} // '' } });
  if (eval { $client->Cat(undef)->load({ id => "t$i" }, undef); 1 }) {
    print "tls-probe: $i ok\n";
  }
  else {
    my $e = $@;
    my $msg = ref $e ? $e->msg : "$e";
    ($msg) = split /\n/, $msg;
    print "tls-probe: $i failed $msg\n";
  }
}
print "tls-probe: ran $n\n";
`


const JAVA_PROBE = String.raw`
import java.util.*;
import voxgig.demosdk.core.*;

public class TlspinProbe {
  public static void main(String[] args) {
    int n = Integer.parseInt(System.getenv("TLS_CASES"));
    for (int i = 1; i <= n; i++) {
      Map<String, Object> tls = new LinkedHashMap<>();
      tls.put("fingerprint", Objects.toString(System.getenv("TLS_PIN_" + i), ""));
      tls.put("ca", Objects.toString(System.getenv("TLS_CA_" + i), ""));
      Map<String, Object> opts = new LinkedHashMap<>();
      opts.put("base", System.getenv("TLS_BASE_" + i));
      opts.put("tls", tls);
      Map<String, Object> match = new LinkedHashMap<>();
      match.put("id", "t" + i);
      try {
        new DemoSDK(opts).cat(null).load(match, null);
        System.out.println("tls-probe: " + i + " ok");
      }
      catch (RuntimeException e) {
        String msg = e instanceof SdkError ? ((SdkError) e).msg : String.valueOf(e.getMessage());
        System.out.println("tls-probe: " + i + " failed " + msg.split("\n")[0]);
      }
    }
    System.out.println("tls-probe: ran " + n);
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.SdkError

class TlspinProbe {
  @Test
  fun tlspinProbe() {
    val n = System.getenv("TLS_CASES").toInt()
    for (i in 1..n) {
      val opts = linkedMapOf<String, Any?>(
        "base" to System.getenv("TLS_BASE_" + i),
        "tls" to linkedMapOf<String, Any?>(
          "fingerprint" to (System.getenv("TLS_PIN_" + i) ?: ""),
          "ca" to (System.getenv("TLS_CA_" + i) ?: ""),
        ),
      )
      try {
        DemoSDK(opts).cat(null).load(linkedMapOf<String, Any?>("id" to "t" + i), null)
        println("tls-probe: " + i + " ok")
      } catch (e: RuntimeException) {
        val msg = if (e is SdkError) e.msg else e.message.toString()
        println("tls-probe: " + i + " failed " + msg.lines().first())
      }
    }
    println("tls-probe: ran " + n)
  }
}
`


const SCALA_PROBE = String.raw`
import java.util.LinkedHashMap
import voxgig.demosdk.core.{DemoSDK, SdkError}

object TlspinProbeMain {
  def main(args: Array[String]): Unit = {
    val n = System.getenv("TLS_CASES").toInt
    for (i <- 1 to n) {
      val tls = new LinkedHashMap[String, Object]()
      tls.put("fingerprint", Option(System.getenv("TLS_PIN_" + i)).getOrElse(""))
      tls.put("ca", Option(System.getenv("TLS_CA_" + i)).getOrElse(""))
      val opts = new LinkedHashMap[String, Object]()
      opts.put("base", System.getenv("TLS_BASE_" + i))
      opts.put("tls", tls)
      val matcher = new LinkedHashMap[String, Object]()
      matcher.put("id", "t" + i)
      try {
        new DemoSDK(opts).cat(null).load(matcher, null)
        println("tls-probe: " + i + " ok")
      }
      catch {
        case e: SdkError => println("tls-probe: " + i + " failed " + e.msg.split("\n")(0))
        case e: RuntimeException => println("tls-probe: " + i + " failed " + String.valueOf(e.getMessage).split("\n")(0))
      }
    }
    println("tls-probe: ran " + n)
  }
}
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[sdk.core :as core]
         '[voxgig.struct :as vs]
         '[sdk.entity.cat :as e-cat]
         '[clojure.string :as str])

(let [n (Integer/parseInt (System/getenv "TLS_CASES"))]
  (doseq [i (range 1 (inc n))]
    (let [env (fn [k] (or (System/getenv (str k i)) ""))
          opts (vs/jm "base" (env "TLS_BASE_")
                      "tls" (vs/jm "fingerprint" (env "TLS_PIN_") "ca" (env "TLS_CA_")))]
      (try
        (e-cat/load (api/cat (api/make-sdk opts) nil) (vs/jm "id" (str "t" i)) nil)
        (println (str "tls-probe: " i " ok"))
        (catch clojure.lang.ExceptionInfo t
          (let [e (core/ex->sdk t)]
            (println (str "tls-probe: " i " failed " (first (str/split-lines (str (core/err-msg e))))))))
        (catch Throwable t
          (println (str "tls-probe: " i " failed " (first (str/split-lines (str (.getMessage t)))))))))
    )
  (println (str "tls-probe: ran " n)))
(shutdown-agents)
`


const CSHARP_PROBE = String.raw`
using DemoSdk;

public static class TlspinProbe
{
    public static void Main()
    {
        var n = int.Parse(Environment.GetEnvironmentVariable("TLS_CASES")!);
        for (var i = 1; i <= n; i++)
        {
            var opts = new Dictionary<string, object?>
            {
                ["base"] = Environment.GetEnvironmentVariable("TLS_BASE_" + i),
                ["tls"] = new Dictionary<string, object?>
                {
                    ["fingerprint"] = Environment.GetEnvironmentVariable("TLS_PIN_" + i) ?? "",
                    ["ca"] = Environment.GetEnvironmentVariable("TLS_CA_" + i) ?? "",
                },
            };
            try
            {
                new DemoSDK(opts).Cat().Load(new Dictionary<string, object?> { ["id"] = "t" + i });
                Console.WriteLine("tls-probe: " + i + " ok");
            }
            catch (Exception e)
            {
                Console.WriteLine("tls-probe: " + i + " failed " + e.Message.Split('\n')[0]);
            }
        }
        Console.WriteLine("tls-probe: ran " + n);
    }
}
`


const RUST_PROBE = String.raw`
use demo_sdk::core::helpers::jo;
use demo_sdk::{DemoEntity, DemoSDK, Value};

#[test]
fn tlspin_probe() {
    let env = |name: &str, i: usize| std::env::var(format!("{}{}", name, i)).unwrap_or_default();
    let n: usize = std::env::var("TLS_CASES").unwrap().parse().unwrap();
    for i in 1..=n {
        let opts = jo(vec![
            ("base", Value::str(env("TLS_BASE_", i))),
            ("tls", jo(vec![("fingerprint", Value::str(env("TLS_PIN_", i))), ("ca", Value::str(env("TLS_CA_", i)))])),
        ]);
        let outcome = match DemoSDK::new(opts) {
            Ok(client) => client.cat(Value::Noval).load(jo(vec![("id", Value::str(format!("t{}", i)))]), Value::Noval)
                .map(|_| ()).map_err(|e| e.msg),
            Err(e) => Err(e.msg),
        };
        match outcome {
            Ok(()) => println!("tls-probe: {} ok", i),
            Err(msg) => println!("tls-probe: {} failed {}", i, msg.lines().next().unwrap_or("")),
        }
    }
    println!("tls-probe: ran {}", n);
}
`


const C_PROBE = String.raw`
#include "sdk.h"
#include "api.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char* env(const char* name, int i) {
  char key[64];
  snprintf(key, sizeof(key), "%s%d", name, i);
  const char* v = getenv(key);
  return NULL == v ? "" : v;
}

int main(void) {
  int n = atoi(getenv("TLS_CASES"));
  for (int i = 1; i <= n; i++) {
    char id[16];
    snprintf(id, sizeof(id), "t%d", i);
    voxgig_value* opts = cmap(2, "base", v_str(env("TLS_BASE_", i)),
      "tls", cmap(2, "fingerprint", v_str(env("TLS_PIN_", i)), "ca", v_str(env("TLS_CA_", i))));
    Entity* e = demo_cat(demo_sdk_new(opts, NULL), NULL);
    PNError* err = NULL;
    e->vt->load(e, cmap(1, "id", v_str(id)), v_map(), &err);
    if (!err) printf("tls-probe: %d ok\n", i);
    else printf("tls-probe: %d failed %.*s\n", i, (int)strcspn(err->msg, "\n"), err->msg);
  }
  printf("tls-probe: ran %d\n", n);
  return 0;
}
`


const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

final class TlspinProbeTest: XCTestCase {
  func testTlspinProbe() throws {
    let env = ProcessInfo.processInfo.environment
    let n = Int(env["TLS_CASES"] ?? "0") ?? 0
    for i in 1...n {
      let tls = vm(("fingerprint", .string(env["TLS_PIN_\(i)"] ?? "")), ("ca", .string(env["TLS_CA_\(i)"] ?? "")))
      let opts = vm(("base", .string(env["TLS_BASE_\(i)"] ?? "")), ("tls", .map(tls)))
      do {
        _ = try DemoSDK(opts).Cat(nil).load(vm(("id", .string("t\(i)"))), nil)
        print("tls-probe: \(i) ok")
      } catch let e as DemoError {
        print("tls-probe: \(i) failed " + (e.message.split(separator: "\n").first.map(String.init) ?? ""))
      } catch {
        print("tls-probe: \(i) failed \(error)")
      }
    }
    print("tls-probe: ran \(n)")
  }
}
`


const LUA_PROBE = String.raw`
local sdk = require("demo_sdk")

local n = tonumber(os.getenv("TLS_CASES"))
for i = 1, n do
  local client = sdk.new({ base = os.getenv("TLS_BASE_" .. i),
    tls = { fingerprint = os.getenv("TLS_PIN_" .. i) or "", ca = os.getenv("TLS_CA_" .. i) or "" } })
  local ok, res, err = pcall(function()
    return client:Cat(nil):load({ id = "t" .. i }, nil)
  end)
  if not ok then
    print("tls-probe: " .. i .. " failed " .. tostring(res):match("[^\n]*"))
  elseif err ~= nil then
    print("tls-probe: " .. i .. " failed " .. tostring(err.msg):match("[^\n]*"))
  else
    print("tls-probe: " .. i .. " ok")
  end
end
print("tls-probe: ran " .. n)
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.TlspinProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  test "tlspin probe" do
    n = String.to_integer(System.get_env("TLS_CASES"))

    for i <- 1..n do
      env = fn name -> System.get_env(name <> Integer.to_string(i)) || "" end
      opts = S.jm(["base", env.("TLS_BASE_"),
        "tls", S.jm(["fingerprint", env.("TLS_PIN_"), "ca", env.("TLS_CA_")])])

      try do
        Demo.Entity.Cat.load(Demo.cat(Demo.new(opts)), S.jm(["id", "t#{i}"]))
        IO.puts("tls-probe: #{i} ok")
      rescue
        e in Demo.Error -> IO.puts("tls-probe: #{i} failed #{hd(String.split(to_string(e.msg), "\n"))}")
      end
    end

    IO.puts("tls-probe: ran #{n}")
  end
end
`


const CPP_PROBE = String.raw`
#include <cstdlib>
#include <iostream>
#include <string>

#include "harness.hpp"

using namespace sdk;

static std::string env(const std::string& name, int i) {
  const char* v = std::getenv((name + std::to_string(i)).c_str());
  return v ? std::string(v) : std::string();
}

int main() {
  int n = std::atoi(std::getenv("TLS_CASES"));
  for (int i = 1; i <= n; i++) {
    Value opts = vmap({
      {"base", Value(env("TLS_BASE_", i))},
      {"tls", vmap({{"fingerprint", Value(env("TLS_PIN_", i))}, {"ca", Value(env("TLS_CA_", i))}})},
    });
    try {
      auto client = std::make_shared<DemoSDK>(opts);
      client->cat()->load(vmap({{"id", Value("t" + std::to_string(i))}}), vmap());
      std::cout << "tls-probe: " << i << " ok" << std::endl;
    }
    catch (const SdkErrorPtr& e) {
      std::cout << "tls-probe: " << i << " failed " << e->msg.substr(0, e->msg.find('\n')) << std::endl;
    }
    catch (const std::exception& e) {
      std::cout << "tls-probe: " << i << " failed " << e.what() << std::endl;
    }
  }
  std::cout << "tls-probe: ran " << n << std::endl;
  return 0;
}
`


const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const Value = sdk.Value;

fn env(name: []const u8, i: usize) []const u8 {
    const environ = std.Io.Threaded.global_single_threaded.environ.process_environ;
    const key = std.fmt.allocPrint(h.A(), "{s}{d}", .{ name, i }) catch return "";
    return environ.getAlloc(h.A(), key) catch "";
}

test "tlspin probe" {
    const environ = std.Io.Threaded.global_single_threaded.environ.process_environ;
    const count = environ.getAlloc(h.A(), "TLS_CASES") catch "0";
    const n = std.fmt.parseInt(usize, count, 10) catch 0;
    var i: usize = 1;
    while (i <= n) : (i += 1) {
        const opts = h.jo(&.{
            .{ "base", h.vstr(env("TLS_BASE_", i)) },
            .{ "tls", h.jo(&.{ .{ "fingerprint", h.vstr(env("TLS_PIN_", i)) }, .{ "ca", h.vstr(env("TLS_CA_", i)) } }) },
        });
        const id = std.fmt.allocPrint(h.A(), "t{d}", .{i}) catch "t";
        switch (sdk.SDK.new(opts)) {
            .ok => |client| switch (client.cat(Value{ .null = {} }).load(h.jo(&.{.{ "id", h.vstr(id) }}), h.omap())) {
                .ok => std.debug.print("tls-probe: {d} ok\n", .{i}),
                .err => |e| std.debug.print("tls-probe: {d} failed {s}\n", .{ i, e.msg }),
            },
            .err => |e| std.debug.print("tls-probe: {d} failed {s}\n", .{ i, e.msg }),
        }
    }
    std.debug.print("tls-probe: ran {d}\n", .{n});
}
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let () =
  let env name i = Option.value ~default:"" (Sys.getenv_opt (name ^ string_of_int i)) in
  let n = int_of_string (Sys.getenv "TLS_CASES") in
  for i = 1 to n do
    let opts = jo [
      ("base", Str (env "TLS_BASE_" i));
      ("tls", jo [("fingerprint", Str (env "TLS_PIN_" i)); ("ca", Str (env "TLS_CA_" i))])] in
    let client = Sdk_client.make opts in
    match (Sdk_client.cat client Noval).e_load (jo [("id", Str ("t" ^ string_of_int i))]) (empty_map ()) with
    | _ -> Printf.printf "tls-probe: %d ok\n%!" i
    | exception Sdk_error_exc e ->
      Printf.printf "tls-probe: %d failed %s\n%!" i (List.hd (String.split_on_char '\n' e.err_msg))
  done;
  Printf.printf "tls-probe: ran %d\n%!" n
`


const TLS_PIN_PROBES: Record<string, string> = {
  node: NODE_PROBE,
  go: GO_PROBE,
  py: PY_PROBE,
  rb: RB_PROBE,
  php: PHP_PROBE,
  perl: PERL_PROBE,
  java: JAVA_PROBE,
  kotlin: KOTLIN_PROBE,
  scala: SCALA_PROBE,
  clojure: CLOJURE_PROBE,
  csharp: CSHARP_PROBE,
  rust: RUST_PROBE,
  c: C_PROBE,
  swift: SWIFT_PROBE,
  lua: LUA_PROBE,
  elixir: ELIXIR_PROBE,
  cpp: CPP_PROBE,
  zig: ZIG_PROBE,
  ocaml: OCAML_PROBE,
}


export type {
  TlsCase,
}

export {
  TLS_CASES,
  TLS_PIN_PROBES,
  tlsOutcomes,
}
