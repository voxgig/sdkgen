// Loads by a numeric id, driven through a generated SDK in test mode. The mock
// takes a seeded record's id from its map key, which is text, so the number a
// caller of an integer id passes has to find the record its text names.
const NUMID_SEED = { badge: { 7: { title: 'seven' }, 8: { title: 'eight' } } }

// Each probe loads the number 8, the text 8, and the number 9, which the mock
// does not hold.
const NUMID_EXPECT = 'eight,eight,missed'

function numidLoaded(out: string): string | null {
  const m = out.match(/numid-probe: ([^\r\n]*)/)
  return null == m ? null : m[1].trim()
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

;(async () => {
  const out = []
  for (const id of [8, '8', 9]) {
    const sdk = SDK.test({ entity: ${JSON.stringify(NUMID_SEED)} })
    try {
      out.push((await sdk.Badge().load({ id })).data().title)
    }
    catch (e) {
      out.push(e.notFound ? 'missed' : String(e))
    }
  }
  console.log('numid-probe: ' + out.join(','))
})()
`


const PY_PROBE = String.raw`
from demo_sdk import DemoSDK

out = []
for eid in (8, '8', 9):
    seed = {'entity': {'badge': {'7': {'title': 'seven'}, '8': {'title': 'eight'}}}}
    try:
        out.append(DemoSDK.test(seed, None).Badge(None).load({'id': eid}, None).data_get()['title'])
    except Exception as e:
        out.append('missed' if e.not_found else str(e))
print('numid-probe: ' + ','.join(out))
`


const GO_PROBE = String.raw`package sdktest

import (
	"errors"
	"fmt"
	"strings"
	"testing"

	sdk "GOMODULE"
)

func TestNumidProbe(t *testing.T) {
	out := []string{}
	for _, id := range []any{8, "8", 9} {
		seed := map[string]any{"entity": map[string]any{"badge": map[string]any{
			"7": map[string]any{"title": "seven"},
			"8": map[string]any{"title": "eight"},
		}}}
		res, err := sdk.TestSDK(seed, nil).Badge(nil).Load(map[string]any{"id": id}, nil)
		var se *sdk.DemoError
		if errors.As(err, &se) && se.NotFound() {
			out = append(out, "missed")
			continue
		}
		if err != nil {
			t.Fatalf("load failed: %v", err)
		}
		rec, _ := res.(map[string]any)
		if ent, ok := res.(sdk.Entity); ok {
			rec, _ = ent.Data().(map[string]any)
		}
		out = append(out, fmt.Sprintf("%v", rec["title"]))
	}
	fmt.Println("numid-probe: " + strings.Join(out, ","))
}
`


const RB_PROBE = String.raw`
require_relative 'Demo_sdk'

out = [8, '8', 9].map do |id|
  seed = { 'entity' => { 'badge' => { '7' => { 'title' => 'seven' }, '8' => { 'title' => 'eight' } } } }
  begin
    DemoSDK.test(seed, nil).Badge(nil).load({ 'id' => id }, nil).data_get['title']
  rescue StandardError => e
    e.not_found? ? 'missed' : e.message
  end
end
puts 'numid-probe: ' + out.join(',')
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

$out = [];
foreach ([8, '8', 9] as $id) {
    $seed = ['entity' => ['badge' => ['7' => ['title' => 'seven'], '8' => ['title' => 'eight']]]];
    try {
        $out[] = DemoSDK::test($seed, null)->Badge(null)->load(['id' => $id], null)->data_get()['title'];
    } catch (\Throwable $e) {
        $out[] = $e->notFound() ? 'missed' : $e->getMessage();
    }
}
echo 'numid-probe: ' . implode(',', $out) . "\n";
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use DemoSDK;

my @out;
for my $id (8, '8', 9) {
  my $seed = { entity => { badge => { 7 => { title => 'seven' }, 8 => { title => 'eight' } } } };
  my $title = eval { DemoSDK->test($seed, undef)->Badge(undef)->load({ id => $id }, undef)->data_get->{title} };
  push @out, defined $title ? $title : $@->not_found ? 'missed' : "$@";
}
print 'numid-probe: ' . join(',', @out) . "\n";
`


const LUA_PROBE = String.raw`
local sdk = require("demo_sdk")

local out = {}
for _, id in ipairs({ 8, "8", 9 }) do
  local seed = { entity = { badge = { ["7"] = { title = "seven" }, ["8"] = { title = "eight" } } } }
  local ent, err = sdk.test(seed, nil):Badge(nil):load({ id = id }, nil)
  table.insert(out, err == nil and ent:data_get().title or err:not_found() and "missed" or tostring(err))
end
print("numid-probe: " .. table.concat(out, ","))
`


const JAVA_PROBE = String.raw`
import java.util.*;
import voxgig.demosdk.core.*;

public class NumidProbe {
  static Map<String, Object> map(Object... kv) {
    Map<String, Object> m = new LinkedHashMap<>();
    for (int i = 0; i < kv.length; i += 2) m.put((String) kv[i], kv[i + 1]);
    return m;
  }

  @SuppressWarnings("unchecked")
  public static void main(String[] args) {
    List<String> out = new ArrayList<>();
    for (Object id : new Object[] { 8, "8", 9 }) {
      Map<String, Object> seed = map("entity", map("badge",
          map("7", map("title", "seven"), "8", map("title", "eight"))));
      try {
        Object ent = DemoSDK.testSDK(seed, null).badge(null).load(map("id", id), null);
        out.add(String.valueOf(((Map<String, Object>) ((Entity) ent).data()).get("title")));
      }
      catch (SdkError e) {
        out.add(e.notFound() ? "missed" : e.getMessage());
      }
    }
    System.out.println("numid-probe: " + String.join(",", out));
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.Entity
import voxgig.demosdk.core.SdkError

class NumidProbe {
  @Test
  fun numidProbe() {
    val out = listOf<Any>(8, "8", 9).map { id ->
      val seed = linkedMapOf<String, Any?>("entity" to linkedMapOf<String, Any?>(
        "badge" to linkedMapOf<String, Any?>(
          "7" to linkedMapOf<String, Any?>("title" to "seven"),
          "8" to linkedMapOf<String, Any?>("title" to "eight"))))
      try {
        val ent: Any? = DemoSDK.testSDK(seed, null).badge(null).load(linkedMapOf<String, Any?>("id" to id), null)
        "" + ((ent as Entity).data() as Map<*, *>)["title"]
      } catch (e: SdkError) {
        if (e.notFound) "missed" else "" + e.message
      }
    }
    println("numid-probe: " + out.joinToString(","))
  }
}
`


const SCALA_PROBE = String.raw`
import java.util.{LinkedHashMap, Map => JMap}
import voxgig.demosdk.core.{DemoSDK, Entity, SdkError}

object NumidProbeMain {
  private def map(kv: (String, Object)*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    kv.foreach { case (k, v) => m.put(k, v) }
    m
  }

  def main(args: Array[String]): Unit = {
    val out = Seq[Object](Integer.valueOf(8), "8", Integer.valueOf(9)).map { id =>
      val seed = map("entity" -> map("badge" -> map(
        "7" -> map("title" -> "seven"), "8" -> map("title" -> "eight"))))
      try {
        val ent: Any = DemoSDK.testSDK(seed, null).badge(null).load(map("id" -> id), null)
        String.valueOf(ent.asInstanceOf[Entity].data().asInstanceOf[JMap[String, Object]].get("title"))
      }
      catch {
        case e: SdkError => if (e.notFound) "missed" else String.valueOf(e.getMessage)
      }
    }
    println("numid-probe: " + out.mkString(","))
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;

public static class NumidProbe
{
    static Dictionary<string, object?> Map(string key, object? val) =>
        new Dictionary<string, object?> { [key] = val };

    public static void Main()
    {
        var output = new List<string>();
        foreach (var id in new object[] { 8, "8", 9 })
        {
            var badges = new Dictionary<string, object?> { ["7"] = Map("title", "seven"), ["8"] = Map("title", "eight") };
            try
            {
                var ent = DemoSDK.TestSDK(Map("entity", Map("badge", badges)), null).Badge().Load(Map("id", id), null);
                var rec = ((IEntity)ent!).Data() as Dictionary<string, object?>;
                output.Add(rec?["title"] + "");
            }
            catch (DemoError e)
            {
                output.Add(e.NotFound ? "missed" : e.Message);
            }
        }
        Console.WriteLine("numid-probe: " + string.Join(",", output));
    }
}
`


const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

final class NumidProbeTest: XCTestCase {
  func map(_ pairs: [(String, Value)]) -> VMap {
    let m = VMap()
    for (key, val) in pairs { m.entries[key] = val }
    return m
  }

  func testNumidProbe() throws {
    var out: [String] = []
    for id in [Value.int(8), Value.string("8"), Value.int(9)] {
      let badges = map([("7", .map(map([("title", .string("seven"))]))), ("8", .map(map([("title", .string("eight"))])))])
      let seed = map([("entity", .map(map([("badge", .map(badges))])))])
      do {
        let ent = try DemoSDK.testSDK(seed, nil).Badge(nil)
        _ = try ent.load(map([("id", id)]), nil)
        out.append(gp(ent.data(), "title").asString ?? "")
      } catch let e as DemoError {
        out.append(e.notFound ? "missed" : e.code)
      }
    }
    print("numid-probe: " + out.joined(separator: ","))
  }
}
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.NumidProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  test "numid probe" do
    out =
      for id <- [8, "8", 9] do
        badges = S.jm(["7", S.jm(["title", "seven"]), "8", S.jm(["title", "eight"])])
        sdk = Demo.test(S.jm(["entity", S.jm(["badge", badges])]), nil)

        try do
          ent = Demo.Entity.Badge.load(Demo.badge(sdk), S.jm(["id", id]))
          S.getprop(Demo.EntityBase.data_get(ent), "title")
        rescue
          e in Demo.Error -> if Demo.Error.not_found?(e), do: "missed", else: e.code
        end
      end

    IO.puts("numid-probe: " <> Enum.join(out, ","))
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[sdk.core :as core]
         '[voxgig.struct :as vs]
         '[clojure.string :as cstr]
         '[sdk.entity.badge :as e-badge])

(defn title [id]
  (let [badges (vs/jm "7" (vs/jm "title" "seven") "8" (vs/jm "title" "eight"))
        sdk (api/test-sdk (vs/jm "entity" (vs/jm "badge" badges)) nil)]
    (try
      (vs/getprop ((:data-get (e-badge/load (api/badge sdk nil) (vs/jm "id" id) nil))) "title")
      (catch clojure.lang.ExceptionInfo t
        (let [e (core/ex->sdk t)]
          (if (core/not-found? e) "missed" (core/err-code e)))))))

(println (str "numid-probe: " (cstr/join "," (map title [8 "8" 9]))))
`


const RUST_PROBE = String.raw`
use demo_sdk::core::helpers::{getp, jo};
use demo_sdk::{test_sdk, DemoEntity, Entity, Value};

#[test]
fn numid_probe() {
    let mut out: Vec<String> = vec![];
    for id in [Value::Num(8.0), Value::str("8"), Value::Num(9.0)] {
        let badges = jo(vec![
            ("7", jo(vec![("title", Value::str("seven"))])),
            ("8", jo(vec![("title", Value::str("eight"))])),
        ]);
        let seed = jo(vec![("entity", jo(vec![("badge", badges)]))]);
        match test_sdk(seed, Value::Noval).badge(Value::Noval).load(jo(vec![("id", id)]), Value::Noval) {
            Ok(ent) => out.push(getp(&ent.data(None), "title").as_str().unwrap_or("").to_string()),
            Err(e) => out.push(if e.not_found() { "missed".to_string() } else { e.code.to_string() }),
        }
    }
    println!("numid-probe: {}", out.join(","));
}
`


const C_PROBE = String.raw`
#include "sdk.h"
#include "api.h"
#include <stdio.h>

int main(void) {
  printf("numid-probe: ");
  for (int i = 0; i < 3; i++) {
    voxgig_value* seed = cmap(1, "entity", cmap(1, "badge", cmap(2,
      "7", cmap(1, "title", v_str("seven")), "8", cmap(1, "title", v_str("eight")))));
    Entity* e = demo_badge(test_sdk(seed, NULL), NULL);
    PNError* err = NULL;
    e->vt->load(e, cmap(1, "id", 0 == i ? v_int(8) : 1 == i ? v_str("8") : v_int(9)), v_map(), &err);
    const char* title = err ? NULL : get_str(e->vt->data(e, NULL), "title");
    printf("%s%s", 0 < i ? "," : "",
      err ? (pn_error_not_found(err) ? "missed" : err->code) : title ? title : "");
  }
  printf("\n");
  return 0;
}
`


const CPP_PROBE = String.raw`
#include <iostream>
#include <string>

#include "harness.hpp"

using namespace sdk;

int main() {
  std::string out;
  for (const Value& id : {Value(int64_t(8)), Value(std::string("8")), Value(int64_t(9))}) {
    Value badges = vmap({
      {"7", vmap({{"title", Value(std::string("seven"))}})},
      {"8", vmap({{"title", Value(std::string("eight"))}})},
    });
    auto client = DemoSDK::testSDK(vmap({{"entity", vmap({{"badge", badges}})}}), Value::undef());
    if (!out.empty()) out += ",";
    try {
      out += as_str(getp(client->badge()->load(vmap({{"id", id}}), vmap())->data(), "title"));
    }
    catch (const SdkErrorPtr& e) {
      out += e->notFound() ? std::string("missed") : e->code;
    }
  }
  std::cout << "numid-probe: " << out << std::endl;
  return 0;
}
`


const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const Value = sdk.Value;

test "numid probe" {
    var out: std.ArrayList([]const u8) = .empty;
    for ([_]Value{ h.vnum(8), h.vstr("8"), h.vnum(9) }) |id| {
        const badges = h.jo(&.{
            .{ "7", h.jo(&.{.{ "title", h.vstr("seven") }}) },
            .{ "8", h.jo(&.{.{ "title", h.vstr("eight") }}) },
        });
        const client = sdk.test_sdk(h.jo(&.{.{ "entity", h.jo(&.{.{ "badge", badges }}) }}), Value{ .null = {} });
        const title = switch (client.badge(Value{ .null = {} }).load(h.jo(&.{.{ "id", id }}), h.omap())) {
            .ok => |ent| h.scalar_str(h.getp(ent.asEntity().data(null), "title")),
            .err => |e| if (e.not_found()) "missed" else e.code,
        };
        out.append(h.A(), title) catch unreachable;
    }
    const joined = std.mem.join(h.A(), ",", out.items) catch unreachable;
    std.debug.print("numid-probe: {s}\n", .{joined});
}
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let () =
  let title id =
    let badges = jo [("7", jo [("title", Str "seven")]); ("8", jo [("title", Str "eight")])] in
    let client = Sdk_client.test_with (jo [("entity", jo [("badge", badges)])]) Noval in
    match (Sdk_client.badge client Noval).e_load (jo [("id", id)]) (empty_map ()) with
    | ent -> (match getp (ent.e_data_get ()) "title" with Str s -> s | _ -> "")
    | exception Sdk_error_exc e -> if Sdk_error.not_found e then "missed" else Sdk_error.code e in
  Printf.printf "numid-probe: %s\n%!" (String.concat "," (List.map title [vint_of 8; Str "8"; vint_of 9]))
`


const NUMID_PROBES: Record<string, string> = {
  node: NODE_PROBE,
  py: PY_PROBE,
  go: GO_PROBE,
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
  NUMID_EXPECT,
  NUMID_PROBES,
  numidLoaded,
}
