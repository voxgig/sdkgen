// What test mode answers through a route that requires a parameter. s2 differs
// from a search of google for coffee in q alone, and s3 in engine alone. A
// volume is reached by its id or by its shelf, and v3 names no shelf.
const REQD_SEED = {
  search: {
    s1: { engine: 'google', q: 'coffee' },
    s2: { engine: 'google', q: 'tea' },
    s3: { engine: 'bing', q: 'coffee' },
  },
  volume: {
    v1: { shelf_id: 'a' },
    v2: { shelf_id: 'b' },
    v3: {},
  },
}

// The ids of: that search; the same, with the engine held by the entity; the
// volumes of shelf b; the one loaded by shelf c; the one updated by shelf b;
// and the volumes left once the one of shelf b is removed.
const REQD_EXPECT = 's1 s1 v2,v3 v3 v2 v1,v3'

function reqdListed(out: string): string | null {
  const m = out.match(/reqd-probe: ([^\r\n]*)/)
  return null == m ? null : m[1].trim()
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

;(async () => {
  const sdk = SDK.test({ entity: ${JSON.stringify(REQD_SEED)} })
  const ids = (list) => list.map((ent) => ent.data().id).sort().join(',')
  const out = [ids(await sdk.Search().list({ engine: 'google', q: 'coffee' }))]
  const held = sdk.Search()
  held.match({ engine: 'google' })
  out.push(ids(await held.list({ q: 'coffee' })))
  out.push(ids(await sdk.Volume().list({ shelf_id: 'b' })))
  out.push((await sdk.Volume().load({ shelf_id: 'c' })).data().id)
  out.push((await sdk.Volume().update({ shelf_id: 'b', title: 'new' })).data().id)
  await sdk.Volume().remove({ shelf_id: 'b' })
  out.push(ids(await sdk.Volume().list({})))
  console.log('reqd-probe: ' + out.join(' '))
})()
`


const PY_PROBE = String.raw`
from demo_sdk import DemoSDK

sdk = DemoSDK.test({'entity': {'search': {
    's1': {'engine': 'google', 'q': 'coffee'},
    's2': {'engine': 'google', 'q': 'tea'},
    's3': {'engine': 'bing', 'q': 'coffee'}},
    'volume': {'v1': {'shelf_id': 'a'}, 'v2': {'shelf_id': 'b'}, 'v3': {}}}}, None)

def ids(listed):
    return ','.join(sorted(str(ent.data_get().get('id')) for ent in listed))

out = [ids(sdk.Search(None).list({'engine': 'google', 'q': 'coffee'}, None))]
held = sdk.Search(None)
held.match_set({'engine': 'google'})
out.append(ids(held.list({'q': 'coffee'}, None)))
out.append(ids(sdk.Volume(None).list({'shelf_id': 'b'}, None)))
out.append(ids([sdk.Volume(None).load({'shelf_id': 'c'}, None)]))
out.append(ids([sdk.Volume(None).update({'shelf_id': 'b', 'title': 'new'}, None)]))
sdk.Volume(None).remove({'shelf_id': 'b'}, None)
out.append(ids(sdk.Volume(None).list({}, None)))
print('reqd-probe: ' + ' '.join(out))
`


const GO_PROBE = String.raw`package sdktest

import (
	"fmt"
	"sort"
	"strings"
	"testing"

	sdk "GOMODULE"
)

func TestReqdProbe(t *testing.T) {
	client := sdk.TestSDK(map[string]any{"entity": map[string]any{
		"search": map[string]any{
			"s1": map[string]any{"engine": "google", "q": "coffee"},
			"s2": map[string]any{"engine": "google", "q": "tea"},
			"s3": map[string]any{"engine": "bing", "q": "coffee"},
		},
		"volume": map[string]any{
			"v1": map[string]any{"shelf_id": "a"},
			"v2": map[string]any{"shelf_id": "b"},
			"v3": map[string]any{},
		},
	}}, nil)
	out := []string{}
	add := func(res any, err error) {
		if err != nil {
			t.Fatalf("a call failed: %v", err)
		}
		list, ok := res.([]any)
		if !ok {
			list = []any{res}
		}
		ids := []string{}
		for _, item := range list {
			rec, _ := item.(sdk.Entity).Data().(map[string]any)
			ids = append(ids, fmt.Sprintf("%v", rec["id"]))
		}
		sort.Strings(ids)
		out = append(out, strings.Join(ids, ","))
	}
	add(client.Search(nil).List(map[string]any{"engine": "google", "q": "coffee"}, nil))
	held := client.Search(nil)
	held.Match(map[string]any{"engine": "google"})
	add(held.List(map[string]any{"q": "coffee"}, nil))
	add(client.Volume(nil).List(map[string]any{"shelf_id": "b"}, nil))
	add(client.Volume(nil).Load(map[string]any{"shelf_id": "c"}, nil))
	add(client.Volume(nil).Update(map[string]any{"shelf_id": "b", "title": "new"}, nil))
	if _, err := client.Volume(nil).Remove(map[string]any{"shelf_id": "b"}, nil); err != nil {
		t.Fatalf("remove failed: %v", err)
	}
	add(client.Volume(nil).List(map[string]any{}, nil))
	fmt.Println("reqd-probe: " + strings.Join(out, " "))
}
`


const RB_PROBE = String.raw`
require_relative 'Demo_sdk'

sdk = DemoSDK.test({ 'entity' => {
  'search' => {
    's1' => { 'engine' => 'google', 'q' => 'coffee' },
    's2' => { 'engine' => 'google', 'q' => 'tea' },
    's3' => { 'engine' => 'bing', 'q' => 'coffee' },
  },
  'volume' => { 'v1' => { 'shelf_id' => 'a' }, 'v2' => { 'shelf_id' => 'b' }, 'v3' => {} },
} }, nil)
ids = ->(listed) { listed.map { |ent| ent.data_get['id'].to_s }.sort.join(',') }

out = [ids.(sdk.Search(nil).list({ 'engine' => 'google', 'q' => 'coffee' }, nil))]
held = sdk.Search(nil)
held.match_set({ 'engine' => 'google' })
out << ids.(held.list({ 'q' => 'coffee' }, nil))
out << ids.(sdk.Volume(nil).list({ 'shelf_id' => 'b' }, nil))
out << ids.([sdk.Volume(nil).load({ 'shelf_id' => 'c' }, nil)])
out << ids.([sdk.Volume(nil).update({ 'shelf_id' => 'b', 'title' => 'new' }, nil)])
sdk.Volume(nil).remove({ 'shelf_id' => 'b' }, nil)
out << ids.(sdk.Volume(nil).list({}, nil))
puts 'reqd-probe: ' + out.join(' ')
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

$sdk = DemoSDK::test(['entity' => [
    'search' => [
        's1' => ['engine' => 'google', 'q' => 'coffee'],
        's2' => ['engine' => 'google', 'q' => 'tea'],
        's3' => ['engine' => 'bing', 'q' => 'coffee'],
    ],
    'volume' => ['v1' => ['shelf_id' => 'a'], 'v2' => ['shelf_id' => 'b'], 'v3' => []],
]], null);
$ids = function (array $listed): string {
    $found = array_map(fn($ent) => (string) $ent->data_get()['id'], $listed);
    sort($found);
    return implode(',', $found);
};

$out = [$ids($sdk->Search(null)->list(['engine' => 'google', 'q' => 'coffee'], null))];
$held = $sdk->Search(null);
$held->match_set(['engine' => 'google']);
$out[] = $ids($held->list(['q' => 'coffee'], null));
$out[] = $ids($sdk->Volume([])->list(['shelf_id' => 'b'], null));
$out[] = $ids([$sdk->Volume([])->load(['shelf_id' => 'c'], null)]);
$out[] = $ids([$sdk->Volume([])->update(['shelf_id' => 'b', 'title' => 'new'], null)]);
$sdk->Volume([])->remove(['shelf_id' => 'b'], null);
$out[] = $ids($sdk->Volume([])->list([], null));
echo 'reqd-probe: ' . implode(' ', $out) . "\n";
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use DemoSDK;

my $sdk = DemoSDK->test({ entity => {
  search => {
    s1 => { engine => 'google', q => 'coffee' },
    s2 => { engine => 'google', q => 'tea' },
    s3 => { engine => 'bing', q => 'coffee' },
  },
  volume => { v1 => { shelf_id => 'a' }, v2 => { shelf_id => 'b' }, v3 => {} },
} }, undef);
sub ids { return join(',', sort map { $_->data_get->{id} } @_) }

my @out = ids(@{ $sdk->Search(undef)->list({ engine => 'google', q => 'coffee' }, undef) });
my $held = $sdk->Search(undef);
$held->match_set({ engine => 'google' });
push @out, ids(@{ $held->list({ q => 'coffee' }, undef) });
push @out, ids(@{ $sdk->Volume(undef)->list({ shelf_id => 'b' }, undef) });
push @out, ids($sdk->Volume(undef)->load({ shelf_id => 'c' }, undef));
push @out, ids($sdk->Volume(undef)->update({ shelf_id => 'b', title => 'new' }, undef));
$sdk->Volume(undef)->remove({ shelf_id => 'b' }, undef);
push @out, ids(@{ $sdk->Volume(undef)->list({}, undef) });
print "reqd-probe: @out\n";
`


const LUA_PROBE = String.raw`
local demo = require("demo_sdk")

local sdk = demo.test({ entity = {
  search = {
    s1 = { engine = "google", q = "coffee" },
    s2 = { engine = "google", q = "tea" },
    s3 = { engine = "bing", q = "coffee" },
  },
  volume = { v1 = { shelf_id = "a" }, v2 = { shelf_id = "b" }, v3 = {} },
} }, nil)

local out = {}
local function add(listed)
  local ids = {}
  for _, ent in ipairs(listed) do
    table.insert(ids, tostring(ent:data_get().id))
  end
  table.sort(ids)
  table.insert(out, table.concat(ids, ","))
end

add(assert(sdk:Search(nil):list({ engine = "google", q = "coffee" }, nil)))
local held = sdk:Search(nil)
held:match_set({ engine = "google" })
add(assert(held:list({ q = "coffee" }, nil)))
add(assert(sdk:Volume({}):list({ shelf_id = "b" }, nil)))
add({ (assert(sdk:Volume({}):load({ shelf_id = "c" }, nil))) })
add({ (assert(sdk:Volume({}):update({ shelf_id = "b", title = "new" }, nil))) })
assert(sdk:Volume({}):remove({ shelf_id = "b" }, nil))
add(assert(sdk:Volume({}):list({}, nil)))
print("reqd-probe: " .. table.concat(out, " "))
`


const JAVA_PROBE = String.raw`
import java.util.*;
import voxgig.demosdk.core.*;

public class ReqdProbe {
  static final List<String> out = new ArrayList<>();

  static Map<String, Object> map(Object... kv) {
    Map<String, Object> m = new LinkedHashMap<>();
    for (int i = 0; i < kv.length; i += 2) m.put((String) kv[i], kv[i + 1]);
    return m;
  }

  static void add(Object found) {
    List<String> ids = new ArrayList<>();
    for (Object item : found instanceof List ? (List<?>) found : List.of(found)) {
      ids.add(String.valueOf(((Map<?, ?>) ((Entity) item).data()).get("id")));
    }
    Collections.sort(ids);
    out.add(String.join(",", ids));
  }

  public static void main(String[] args) {
    DemoSDK sdk = DemoSDK.testSDK(map("entity", map(
        "search", map(
            "s1", map("engine", "google", "q", "coffee"),
            "s2", map("engine", "google", "q", "tea"),
            "s3", map("engine", "bing", "q", "coffee")),
        "volume", map("v1", map("shelf_id", "a"), "v2", map("shelf_id", "b"), "v3", map()))), null);
    add(sdk.search(null).list(map("engine", "google", "q", "coffee"), null));
    var held = sdk.search(null);
    held.match(map("engine", "google"));
    add(held.list(map("q", "coffee"), null));
    add(sdk.volume(null).list(map("shelf_id", "b"), null));
    add(sdk.volume(null).load(map("shelf_id", "c"), null));
    add(sdk.volume(null).update(map("shelf_id", "b", "title", "new"), null));
    sdk.volume(null).remove(map("shelf_id", "b"), null);
    add(sdk.volume(null).list(map(), null));
    System.out.println("reqd-probe: " + String.join(" ", out));
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.Entity

class ReqdProbe {
  private fun map(vararg pairs: Pair<String, Any?>) = linkedMapOf<String, Any?>(*pairs)

  private fun ids(found: Any?): String =
    (found as? List<*> ?: listOf(found))
      .map { item -> "" + ((item as Entity).data() as Map<*, *>)["id"] }.sorted().joinToString(",")

  @Test
  fun reqdProbe() {
    val sdk = DemoSDK.testSDK(map("entity" to map(
      "search" to map(
        "s1" to map("engine" to "google", "q" to "coffee"),
        "s2" to map("engine" to "google", "q" to "tea"),
        "s3" to map("engine" to "bing", "q" to "coffee")),
      "volume" to map("v1" to map("shelf_id" to "a"), "v2" to map("shelf_id" to "b"), "v3" to map()))), null)
    val held = sdk.search(null)
    held.match(map("engine" to "google"))
    val out = mutableListOf(
      ids(sdk.search(null).list(map("engine" to "google", "q" to "coffee"), null)),
      ids(held.list(map("q" to "coffee"), null)),
      ids(sdk.volume(null).list(map("shelf_id" to "b"), null)),
      ids(sdk.volume(null).load(map("shelf_id" to "c"), null)),
      ids(sdk.volume(null).update(map("shelf_id" to "b", "title" to "new"), null)))
    sdk.volume(null).remove(map("shelf_id" to "b"), null)
    out.add(ids(sdk.volume(null).list(map(), null)))
    println("reqd-probe: " + out.joinToString(" "))
  }
}
`


const SCALA_PROBE = String.raw`
import java.util.{ArrayList, Collections, LinkedHashMap, List => JList, Map => JMap}
import voxgig.demosdk.core.{DemoSDK, Entity}

object ReqdProbeMain {
  private def map(kv: (String, Object)*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    kv.foreach { case (k, v) => m.put(k, v) }
    m
  }

  def main(args: Array[String]): Unit = {
    val seed = map("entity" -> map("search" -> map(
      "s1" -> map("engine" -> "google", "q" -> "coffee"),
      "s2" -> map("engine" -> "google", "q" -> "tea"),
      "s3" -> map("engine" -> "bing", "q" -> "coffee"))))
    val listed = DemoSDK.testSDK(seed, null).search(null)
      .list(map("engine" -> "google", "q" -> "coffee"), null).asInstanceOf[JList[Object]]
    val out = new ArrayList[String]()
    listed.forEach { item =>
      val rec = item.asInstanceOf[Entity].data().asInstanceOf[JMap[String, Object]]
      out.add(String.valueOf(rec.get("id")))
    }
    Collections.sort(out)
    println("reqd-probe: " + String.join(",", out))
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;

public static class ReqdProbe
{
    static Dictionary<string, object?> Rec(string engine, string q) =>
        new Dictionary<string, object?> { ["engine"] = engine, ["q"] = q };

    public static void Main()
    {
        var seed = new Dictionary<string, object?>
        {
            ["entity"] = new Dictionary<string, object?>
            {
                ["search"] = new Dictionary<string, object?>
                {
                    ["s1"] = Rec("google", "coffee"), ["s2"] = Rec("google", "tea"), ["s3"] = Rec("bing", "coffee"),
                },
            },
        };
        var listed = DemoSDK.TestSDK(seed, null).Search().List(Rec("google", "coffee"), null)
            as List<object?> ?? new List<object?>();
        var output = new List<string>();
        foreach (var item in listed)
        {
            var rec = ((IEntity)item!).Data() as Dictionary<string, object?>;
            output.Add(rec?["id"] + "");
        }
        output.Sort(StringComparer.Ordinal);
        Console.WriteLine("reqd-probe: " + string.Join(",", output));
    }
}
`


const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

final class ReqdProbeTest: XCTestCase {
  func rec(_ engine: String, _ q: String) -> VMap {
    let m = VMap()
    m.entries["engine"] = .string(engine)
    m.entries["q"] = .string(q)
    return m
  }

  func testReqdProbe() throws {
    let searches = VMap()
    searches.entries["s1"] = .map(rec("google", "coffee"))
    searches.entries["s2"] = .map(rec("google", "tea"))
    searches.entries["s3"] = .map(rec("bing", "coffee"))
    let entity = VMap()
    entity.entries["search"] = .map(searches)
    let seed = VMap()
    seed.entries["entity"] = .map(entity)

    let listed = try DemoSDK.testSDK(seed, nil).Search(nil).list(rec("google", "coffee"), nil)
    var out: [String] = []
    for item in listed.asList?.items ?? [] {
      var record = item
      if case .native(let ref) = item, let ent = ref.value as? Entity {
        record = ent.data()
      }
      out.append(gp(record, "id").asString ?? "")
    }
    print("reqd-probe: " + out.sorted().joined(separator: ","))
  }
}
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.ReqdProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  test "reqd probe" do
    rec = fn engine, q -> S.jm(["engine", engine, "q", q]) end
    searches = S.jm(["s1", rec.("google", "coffee"), "s2", rec.("google", "tea"), "s3", rec.("bing", "coffee")])
    sdk = Demo.test(S.jm(["entity", S.jm(["search", searches])]), nil)
    result = Demo.Entity.Search.list(Demo.search(sdk), rec.("google", "coffee"))

    listed =
      for i <- 0..(S.size(result) - 1)//1 do
        "#{S.getprop(Demo.EntityBase.data_get(S.getelem(result, i)), "id")}"
      end

    IO.puts("reqd-probe: " <> (listed |> Enum.sort() |> Enum.join(",")))
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[voxgig.struct :as vs]
         '[clojure.string :as cstr]
         '[sdk.entity.search :as e-search])

(defn rec [engine q] (vs/jm "engine" engine "q" q))

(def sdk (api/test-sdk (vs/jm "entity" (vs/jm "search" (vs/jm "s1" (rec "google" "coffee")
                                                                   "s2" (rec "google" "tea")
                                                                   "s3" (rec "bing" "coffee"))))
                       nil))

(def listed (e-search/list (api/search sdk nil) (rec "google" "coffee") nil))

(println (str "reqd-probe: "
              (cstr/join "," (sort (map (fn [item] (str (vs/getprop ((:data-get item)) "id"))) listed)))))
`


const RUST_PROBE = String.raw`
use demo_sdk::core::helpers::{getp, jo};
use demo_sdk::{test_sdk, DemoEntity, Entity, Value};
use std::rc::Rc;

fn id<E: Entity>(ent: &Rc<E>) -> String {
    getp(&ent.data(None), "id").as_str().unwrap_or("").to_string()
}

fn ids<E: Entity>(listed: Vec<Rc<E>>) -> String {
    let mut out: Vec<String> = listed.iter().map(id).collect();
    out.sort();
    out.join(",")
}

fn texts(pairs: &[(&str, &str)]) -> Value {
    jo(pairs.iter().map(|(key, val)| (*key, Value::str(*val))).collect())
}

#[test]
fn reqd_probe() {
    let none = || Value::Noval;
    let sdk = test_sdk(jo(vec![("entity", jo(vec![
        ("search", jo(vec![
            ("s1", texts(&[("engine", "google"), ("q", "coffee")])),
            ("s2", texts(&[("engine", "google"), ("q", "tea")])),
            ("s3", texts(&[("engine", "bing"), ("q", "coffee")])),
        ])),
        ("volume", jo(vec![
            ("v1", texts(&[("shelf_id", "a")])),
            ("v2", texts(&[("shelf_id", "b")])),
            ("v3", texts(&[])),
        ])),
    ]))]), none());
    let held = sdk.search(none());
    held.matchv(Some(&texts(&[("engine", "google")])));
    let shelf_b = texts(&[("shelf_id", "b")]);
    let update = texts(&[("shelf_id", "b"), ("title", "new")]);
    let mut out = vec![
        ids(sdk.search(none()).list(texts(&[("engine", "google"), ("q", "coffee")]), none()).expect("list")),
        ids(held.list(texts(&[("q", "coffee")]), none()).expect("held list")),
        ids(sdk.volume(none()).list(shelf_b.clone(), none()).expect("list by shelf")),
        id(&sdk.volume(none()).load(texts(&[("shelf_id", "c")]), none()).expect("load")),
        id(&sdk.volume(none()).update(update, none()).expect("update")),
    ];
    sdk.volume(none()).remove(shelf_b, none()).expect("remove");
    out.push(ids(sdk.volume(none()).list(texts(&[]), none()).expect("list what is left")));
    println!("reqd-probe: {}", out.join(" "));
}
`


const C_PROBE = String.raw`
#include "sdk.h"
#include "api.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static voxgig_value* rec(const char* engine, const char* q) {
  return cmap(2, "engine", v_str(engine), "q", v_str(q));
}

static voxgig_value* shelf(const char* id) {
  return cmap(1, "shelf_id", v_str(id));
}

static int byid(const void* a, const void* b) {
  return strcmp((const char*)a, (const char*)b);
}

static const char* id_of(Entity* e) {
  const char* id = e ? get_str(e->vt->data(e, NULL), "id") : NULL;
  return id ? id : "";
}

static void list(Entity* e, voxgig_value* reqmatch) {
  PNError* err = NULL;
  Entity** items = e->vt->list(e, reqmatch, NULL, &err);
  char ids[16][64];
  int n = 0;
  for (; !err && n < 16 && items[n]; n++) snprintf(ids[n], sizeof(ids[n]), "%s", id_of(items[n]));
  qsort(ids, n, sizeof(ids[0]), byid);
  for (int i = 0; i < n; i++) printf("%s%s", 0 < i ? "," : "", ids[i]);
  printf("%s ", err ? pn_error_str(err) : "");
}

int main(void) {
  voxgig_value* searches = cmap(3,
    "s1", rec("google", "coffee"), "s2", rec("google", "tea"), "s3", rec("bing", "coffee"));
  voxgig_value* volumes = cmap(3, "v1", shelf("a"), "v2", shelf("b"), "v3", v_map());
  DemoSDK* sdk = test_sdk(cmap(1, "entity", cmap(2, "search", searches, "volume", volumes)), NULL);

  printf("reqd-probe: ");
  list(demo_search(sdk, NULL), rec("google", "coffee"));
  Entity* held = demo_search(sdk, NULL);
  held->vt->matchv(held, cmap(1, "engine", v_str("google")));
  list(held, cmap(1, "q", v_str("coffee")));
  list(demo_volume(sdk, NULL), shelf("b"));

  PNError* err = NULL;
  Entity* e = demo_volume(sdk, NULL);
  printf("%s ", id_of(e->vt->load(e, shelf("c"), v_map(), &err)));
  e = demo_volume(sdk, NULL);
  voxgig_value* change = cmap(2, "shelf_id", v_str("b"), "title", v_str("new"));
  printf("%s ", id_of(e->vt->update(e, change, v_map(), &err)));
  e = demo_volume(sdk, NULL);
  e->vt->remove(e, shelf("b"), v_map(), &err);
  list(demo_volume(sdk, NULL), v_map());
  printf("%s\n", err ? pn_error_str(err) : "");
  return 0;
}
`


const CPP_PROBE = String.raw`
#include <algorithm>
#include <iostream>
#include <string>
#include <vector>

#include "harness.hpp"

using namespace sdk;

static Value str(const std::string& text) { return Value(text); }

static Value record(const std::string& engine, const std::string& q) {
  return vmap({{"engine", str(engine)}, {"q", str(q)}});
}

static Value shelf(const std::string& id) { return vmap({{"shelf_id", str(id)}}); }

template <typename Listed>
static std::string ids(const Listed& listed) {
  std::vector<std::string> out;
  for (const auto& ent : listed) out.push_back(as_str(getp(ent->data(), "id")));
  std::sort(out.begin(), out.end());
  std::string joined;
  for (size_t i = 0; i < out.size(); i++) joined += (0 < i ? "," : "") + out[i];
  return joined;
}

int main() {
  Value searches = vmap({
    {"s1", record("google", "coffee")},
    {"s2", record("google", "tea")},
    {"s3", record("bing", "coffee")},
  });
  Value volumes = vmap({{"v1", shelf("a")}, {"v2", shelf("b")}, {"v3", vmap()}});
  auto client = DemoSDK::testSDK(
      vmap({{"entity", vmap({{"search", searches}, {"volume", volumes}})}}), Value::undef());

  std::string out = ids(client->search()->list(record("google", "coffee"), vmap()));
  auto held = client->search();
  held->match(vmap({{"engine", str("google")}}));
  out += " " + ids(held->list(vmap({{"q", str("coffee")}}), vmap()));
  out += " " + ids(client->volume()->list(shelf("b"), vmap()));
  out += " " + as_str(getp(client->volume()->load(shelf("c"), vmap())->data(), "id"));
  Value change = vmap({{"shelf_id", str("b")}, {"title", str("new")}});
  out += " " + as_str(getp(client->volume()->update(change, vmap())->data(), "id"));
  client->volume()->remove(shelf("b"), vmap());
  out += " " + ids(client->volume()->list(vmap(), vmap()));
  std::cout << "reqd-probe: " << out << std::endl;
  return 0;
}
`


const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const Value = sdk.Value;

fn record(engine: []const u8, q: []const u8) Value {
    return h.jo(&.{ .{ "engine", h.vstr(engine) }, .{ "q", h.vstr(q) } });
}

fn before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

test "reqd probe" {
    const seed = h.jo(&.{.{ "entity", h.jo(&.{.{ "search", h.jo(&.{
        .{ "s1", record("google", "coffee") },
        .{ "s2", record("google", "tea") },
        .{ "s3", record("bing", "coffee") },
    }) }}) }});
    const client = sdk.test_sdk(seed, Value{ .null = {} });
    const listed = switch (client.search(Value{ .null = {} }).list(record("google", "coffee"), h.omap())) {
        .ok => |items| items,
        .err => |e| {
            std.debug.print("list failed: {s}\n", .{e.msg});
            return error.ListFailed;
        },
    };
    var out: std.ArrayList([]const u8) = .empty;
    for (listed) |ent| {
        out.append(h.A(), h.scalar_str(h.getp(ent.asEntity().data(null), "id"))) catch unreachable;
    }
    std.mem.sort([]const u8, out.items, {}, before);
    const joined = std.mem.join(h.A(), ",", out.items) catch unreachable;
    std.debug.print("reqd-probe: {s}\n", .{joined});
}
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let record engine q = jo [("engine", Str engine); ("q", Str q)]

let () =
  let seed = jo [("entity", jo [("search", jo [("s1", record "google" "coffee");
                                               ("s2", record "google" "tea");
                                               ("s3", record "bing" "coffee")])])] in
  let client = Sdk_client.test_with seed Noval in
  let listed = (Sdk_client.search client Noval).e_list (record "google" "coffee") (empty_map ()) in
  let str v = match v with Str s -> s | _ -> "" in
  let out = List.map (fun e -> str (getp (e.e_data_get ()) "id")) listed in
  Printf.printf "reqd-probe: %s\n%!" (String.concat "," (List.sort compare out))
`


const REQD_PROBES: Record<string, string> = {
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
  REQD_SEED,
  REQD_EXPECT,
  REQD_PROBES,
  reqdListed,
}
