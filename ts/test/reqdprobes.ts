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

  private def ids(found: Any): String = {
    val listed = found match {
      case list: JList[_] => list.asInstanceOf[JList[Object]]
      case one => Collections.singletonList(one.asInstanceOf[Object])
    }
    val out = new ArrayList[String]()
    listed.forEach { item =>
      val rec = item.asInstanceOf[Entity].data().asInstanceOf[JMap[String, Object]]
      out.add(String.valueOf(rec.get("id")))
    }
    Collections.sort(out)
    String.join(",", out)
  }

  def main(args: Array[String]): Unit = {
    val sdk = DemoSDK.testSDK(map("entity" -> map(
      "search" -> map(
        "s1" -> map("engine" -> "google", "q" -> "coffee"),
        "s2" -> map("engine" -> "google", "q" -> "tea"),
        "s3" -> map("engine" -> "bing", "q" -> "coffee")),
      "volume" -> map(
        "v1" -> map("shelf_id" -> "a"), "v2" -> map("shelf_id" -> "b"), "v3" -> map()))), null)
    val held = sdk.search(null)
    held.matchArgs(map("engine" -> "google"))
    val out = Seq(
      ids(sdk.search(null).list(map("engine" -> "google", "q" -> "coffee"), null)),
      ids(held.list(map("q" -> "coffee"), null)),
      ids(sdk.volume(null).list(map("shelf_id" -> "b"), null)),
      ids(sdk.volume(null).load(map("shelf_id" -> "c"), null)),
      ids(sdk.volume(null).update(map("shelf_id" -> "b", "title" -> "new"), null)))
    sdk.volume(null).remove(map("shelf_id" -> "b"), null)
    println("reqd-probe: " + (out :+ ids(sdk.volume(null).list(map(), null))).mkString(" "))
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;

public static class ReqdProbe
{
    static Dictionary<string, object?> Map(params (string Key, object? Val)[] pairs)
    {
        var map = new Dictionary<string, object?>();
        foreach (var (key, val) in pairs) { map[key] = val; }
        return map;
    }

    static string Ids(object? found)
    {
        var ids = new List<string>();
        foreach (var item in found as List<object?> ?? new List<object?> { found })
        {
            ids.Add((((IEntity)item!).Data() as Dictionary<string, object?>)?["id"] + "");
        }
        ids.Sort(StringComparer.Ordinal);
        return string.Join(",", ids);
    }

    public static void Main()
    {
        var sdk = DemoSDK.TestSDK(Map(("entity", Map(
            ("search", Map(
                ("s1", Map(("engine", "google"), ("q", "coffee"))),
                ("s2", Map(("engine", "google"), ("q", "tea"))),
                ("s3", Map(("engine", "bing"), ("q", "coffee"))))),
            ("volume", Map(("v1", Map(("shelf_id", "a"))), ("v2", Map(("shelf_id", "b"))), ("v3", Map())))))), null);
        var held = sdk.Search();
        held.Match(Map(("engine", "google")));
        var output = new List<string>
        {
            Ids(sdk.Search().List(Map(("engine", "google"), ("q", "coffee")), null)),
            Ids(held.List(Map(("q", "coffee")), null)),
            Ids(sdk.Volume().List(Map(("shelf_id", "b")), null)),
            Ids(sdk.Volume().Load(Map(("shelf_id", "c")), null)),
            Ids(sdk.Volume().Update(Map(("shelf_id", "b"), ("title", "new")), null)),
        };
        sdk.Volume().Remove(Map(("shelf_id", "b")), null);
        output.Add(Ids(sdk.Volume().List(Map(), null)));
        Console.WriteLine("reqd-probe: " + string.Join(" ", output));
    }
}
`


const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

final class ReqdProbeTest: XCTestCase {
  func map(_ pairs: [(String, Value)]) -> VMap {
    let m = VMap()
    for (key, val) in pairs { m.entries[key] = val }
    return m
  }

  func texts(_ pairs: [(String, String)]) -> VMap {
    return map(pairs.map { ($0.0, Value.string($0.1)) })
  }

  func ids(_ listed: Value) -> String {
    let out = (listed.asList?.items ?? []).map { (item: Value) -> String in
      if case .native(let ref) = item, let ent = ref.value as? Entity {
        return gp(ent.data(), "id").asString ?? ""
      }
      return gp(item, "id").asString ?? ""
    }
    return out.sorted().joined(separator: ",")
  }

  func testReqdProbe() throws {
    let searches = map([
      ("s1", .map(texts([("engine", "google"), ("q", "coffee")]))),
      ("s2", .map(texts([("engine", "google"), ("q", "tea")]))),
      ("s3", .map(texts([("engine", "bing"), ("q", "coffee")]))),
    ])
    let volumes = map([
      ("v1", .map(texts([("shelf_id", "a")]))), ("v2", .map(texts([("shelf_id", "b")]))), ("v3", .map(VMap())),
    ])
    let sdk = try DemoSDK.testSDK(
      map([("entity", .map(map([("search", .map(searches)), ("volume", .map(volumes))])))]), nil)

    var out = [ids(try sdk.Search(nil).list(texts([("engine", "google"), ("q", "coffee")]), nil))]
    let held = sdk.Search(nil)
    held.matchv(.map(texts([("engine", "google")])))
    out.append(ids(try held.list(texts([("q", "coffee")]), nil)))
    out.append(ids(try sdk.Volume(nil).list(texts([("shelf_id", "b")]), nil)))
    let loaded = sdk.Volume(nil)
    _ = try loaded.load(texts([("shelf_id", "c")]), nil)
    out.append(gp(loaded.data(), "id").asString ?? "")
    let updated = sdk.Volume(nil)
    _ = try updated.update(texts([("shelf_id", "b"), ("title", "new")]), nil)
    out.append(gp(updated.data(), "id").asString ?? "")
    _ = try sdk.Volume(nil).remove(texts([("shelf_id", "b")]), nil)
    out.append(ids(try sdk.Volume(nil).list(VMap(), nil)))
    print("reqd-probe: " + out.joined(separator: " "))
  }
}
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.ReqdProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S
  alias Demo.Entity.{Search, Volume}

  defp id(ent), do: "#{S.getprop(Demo.EntityBase.data_get(ent), "id")}"

  defp ids(listed) do
    found = for i <- 0..(S.size(listed) - 1)//1, do: id(S.getelem(listed, i))
    found |> Enum.sort() |> Enum.join(",")
  end

  test "reqd probe" do
    rec = fn engine, q -> S.jm(["engine", engine, "q", q]) end
    searches = S.jm(["s1", rec.("google", "coffee"), "s2", rec.("google", "tea"), "s3", rec.("bing", "coffee")])
    volumes = S.jm(["v1", S.jm(["shelf_id", "a"]), "v2", S.jm(["shelf_id", "b"]), "v3", S.jm([])])
    sdk = Demo.test(S.jm(["entity", S.jm(["search", searches, "volume", volumes])]), nil)

    held = Demo.search(sdk)
    Search.match_set(held, S.jm(["engine", "google"]))

    found = [
      ids(Search.list(Demo.search(sdk), rec.("google", "coffee"))),
      ids(Search.list(held, S.jm(["q", "coffee"]))),
      ids(Volume.list(Demo.volume(sdk), S.jm(["shelf_id", "b"]))),
      id(Volume.load(Demo.volume(sdk), S.jm(["shelf_id", "c"]))),
      id(Volume.update(Demo.volume(sdk), S.jm(["shelf_id", "b", "title", "new"])))
    ]

    Volume.remove(Demo.volume(sdk), S.jm(["shelf_id", "b"]))
    left = ids(Volume.list(Demo.volume(sdk), S.jm([])))
    IO.puts("reqd-probe: " <> Enum.join(found ++ [left], " "))
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[voxgig.struct :as vs]
         '[clojure.string :as cstr]
         '[sdk.entity.search :as e-search]
         '[sdk.entity.volume :as e-volume])

(defn rec [engine q] (vs/jm "engine" engine "q" q))

(defn id [ent] (str (vs/getprop ((:data-get ent)) "id")))

(defn ids [listed] (cstr/join "," (sort (map id listed))))

(def sdk (api/test-sdk
          (vs/jm "entity" (vs/jm
            "search" (vs/jm "s1" (rec "google" "coffee") "s2" (rec "google" "tea") "s3" (rec "bing" "coffee"))
            "volume" (vs/jm "v1" (vs/jm "shelf_id" "a") "v2" (vs/jm "shelf_id" "b") "v3" (vs/jm))))
          nil))

(defn volume [] (api/volume sdk nil))

(let [held (api/search sdk nil)
      _ ((:match-set held) (vs/jm "engine" "google"))
      found [(ids (e-search/list (api/search sdk nil) (rec "google" "coffee") nil))
             (ids (e-search/list held (vs/jm "q" "coffee") nil))
             (ids (e-volume/list (volume) (vs/jm "shelf_id" "b") nil))
             (id (e-volume/load (volume) (vs/jm "shelf_id" "c") nil))
             (id (e-volume/update (volume) (vs/jm "shelf_id" "b" "title" "new") nil))]]
  (e-volume/remove (volume) (vs/jm "shelf_id" "b") nil)
  (println (str "reqd-probe: " (cstr/join " " (conj found (ids (e-volume/list (volume) (vs/jm) nil)))))))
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

const none = Value{ .null = {} };

fn record(engine: []const u8, q: []const u8) Value {
    return h.jo(&.{ .{ "engine", h.vstr(engine) }, .{ "q", h.vstr(q) } });
}

fn shelf(id: []const u8) Value {
    return h.jo(&.{.{ "shelf_id", h.vstr(id) }});
}

fn before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn idOf(ent: anytype) []const u8 {
    return h.scalar_str(h.getp(ent.asEntity().data(null), "id"));
}

fn one(found: anytype) []const u8 {
    return switch (found) {
        .ok => |ent| idOf(ent),
        .err => |e| e.msg,
    };
}

fn ids(found: anytype) []const u8 {
    const listed = switch (found) {
        .ok => |items| items,
        .err => |e| return e.msg,
    };
    var out: std.ArrayList([]const u8) = .empty;
    for (listed) |ent| {
        out.append(h.A(), idOf(ent)) catch unreachable;
    }
    std.mem.sort([]const u8, out.items, {}, before);
    return std.mem.join(h.A(), ",", out.items) catch unreachable;
}

test "reqd probe" {
    const client = sdk.test_sdk(h.jo(&.{.{ "entity", h.jo(&.{
        .{ "search", h.jo(&.{
            .{ "s1", record("google", "coffee") },
            .{ "s2", record("google", "tea") },
            .{ "s3", record("bing", "coffee") },
        }) },
        .{ "volume", h.jo(&.{ .{ "v1", shelf("a") }, .{ "v2", shelf("b") }, .{ "v3", h.omap() } }) },
    }) }}), none);
    const change = h.jo(&.{ .{ "shelf_id", h.vstr("b") }, .{ "title", h.vstr("new") } });

    std.debug.print("reqd-probe: {s}", .{ids(client.search(none).list(record("google", "coffee"), h.omap()))});
    const held = client.search(none);
    _ = held.asEntity().matchv(h.jo(&.{.{ "engine", h.vstr("google") }}));
    std.debug.print(" {s}", .{ids(held.list(h.jo(&.{.{ "q", h.vstr("coffee") }}), h.omap()))});
    std.debug.print(" {s}", .{ids(client.volume(none).list(shelf("b"), h.omap()))});
    std.debug.print(" {s}", .{one(client.volume(none).load(shelf("c"), h.omap()))});
    std.debug.print(" {s}", .{one(client.volume(none).update(change, h.omap()))});
    _ = client.volume(none).remove(shelf("b"), h.omap());
    std.debug.print(" {s}\n", .{ids(client.volume(none).list(h.omap(), h.omap()))});
}
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let record engine q = jo [("engine", Str engine); ("q", Str q)]

let shelf id = jo [("shelf_id", Str id)]

let id_of e = match getp (e.e_data_get ()) "id" with Str s -> s | _ -> ""

let ids listed = String.concat "," (List.sort compare (List.map id_of listed))

let () =
  let searches = jo [("s1", record "google" "coffee"); ("s2", record "google" "tea"); ("s3", record "bing" "coffee")] in
  let volumes = jo [("v1", shelf "a"); ("v2", shelf "b"); ("v3", empty_map ())] in
  let client = Sdk_client.test_with (jo [("entity", jo [("search", searches); ("volume", volumes)])]) Noval in
  let volume () = Sdk_client.volume client Noval in
  let first = ids ((Sdk_client.search client Noval).e_list (record "google" "coffee") (empty_map ())) in
  let held = Sdk_client.search client Noval in
  held.e_match_set (jo [("engine", Str "google")]);
  let second = ids (held.e_list (jo [("q", Str "coffee")]) (empty_map ())) in
  let third = ids ((volume ()).e_list (shelf "b") (empty_map ())) in
  let loaded = id_of ((volume ()).e_load (shelf "c") (empty_map ())) in
  let updated = id_of ((volume ()).e_update (jo [("shelf_id", Str "b"); ("title", Str "new")]) (empty_map ())) in
  ignore ((volume ()).e_remove (shelf "b") (empty_map ()));
  let left = ids ((volume ()).e_list (empty_map ()) (empty_map ())) in
  Printf.printf "reqd-probe: %s\n%!" (String.concat " " [first; second; third; loaded; updated; left])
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
