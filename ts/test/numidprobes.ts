// The mock takes a seeded record's id from its map key, which is text.
const NUMID_SEED = { badge: { 7: { title: 'seven' }, 8: { title: 'eight' } } }

// Loads by the ids 8, '8' and 9, then a record created with the number 6: the kind of
// its id, its loads by 6 and by '6', and one after a remove by '6'.
const NUMID_EXPECT = 'eight,eight,missed,number,six,six,missed'

function numidLoaded(out: string): string | null {
  const m = out.match(/numid-probe: ([^\r\n]*)/)
  return null == m ? null : m[1].trim()
}


// Then each probe finds a record by the parameter its route names, `nova_id`:
// one seeded without it by its key, one seeded with another value by that
// value, the first by an update, and one created for an entity nobody seeded.
const OWNID_EXPECT = 'first,second,changed,made'

function ownidFound(out: string): string | null {
  const m = out.match(/ownid-probe: ([^\r\n]*)/)
  return null == m ? null : m[1].trim()
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

;(async () => {
  const title = async (found) => {
    try {
      return (await found()).data().title
    }
    catch (e) {
      return e.notFound ? 'missed' : String(e)
    }
  }

  const out = []
  for (const id of [8, '8', 9]) {
    const sdk = SDK.test({ entity: ${JSON.stringify(NUMID_SEED)} })
    out.push(await title(() => sdk.Badge().load({ id })))
  }
  const sdk = SDK.test({ entity: {} })
  out.push(typeof (await sdk.Finding().create({ id: 6, title: 'six' })).data().id)
  out.push(await title(() => sdk.Finding().load({ id: 6 })))
  out.push(await title(() => sdk.Finding().load({ id: '6' })))
  await sdk.Finding().remove({ id: '6' })
  out.push(await title(() => sdk.Finding().load({ id: 6 })))
  console.log('numid-probe: ' + out.join(','))

  const nova = (entity) => SDK.test({ entity }).Nova()
  const seed = () => ({ nova: { n1: { title: 'first' }, n2: { nova_id: 'own', title: 'second' } } })
  const unseeded = SDK.test({ entity: {} })
  console.log('ownid-probe: ' + [
    await title(() => nova(seed()).load({ nova_id: 'n1' })),
    await title(() => nova(seed()).load({ nova_id: 'own' })),
    await title(() => nova(seed()).update({ nova_id: 'n1', title: 'changed' })),
    await title(async () => unseeded.Nova().load({
      nova_id: (await unseeded.Nova().create({ title: 'made' })).data().nova_id
    })),
  ].join(','))
})()
`


const PY_PROBE = String.raw`
from demo_sdk import DemoSDK


def title(found):
    try:
        return found().data_get()['title']
    except Exception as e:
        return 'missed' if e.not_found else str(e)


def load_badge(eid):
    seed = {'entity': {'badge': {'7': {'title': 'seven'}, '8': {'title': 'eight'}}}}
    return DemoSDK.test(seed, None).Badge(None).load({'id': eid}, None)


def six():
    sdk = DemoSDK.test({'entity': {}}, None)
    made = sdk.Finding(None).create({'id': 6, 'title': 'six'}, None).data_get()
    yield 'number' if 6 == made['id'] else 'text'
    yield title(lambda: sdk.Finding(None).load({'id': 6}, None))
    yield title(lambda: sdk.Finding(None).load({'id': '6'}, None))
    sdk.Finding(None).remove({'id': '6'}, None)
    yield title(lambda: sdk.Finding(None).load({'id': 6}, None))


print('numid-probe: ' + ','.join([title(lambda: load_badge(eid)) for eid in (8, '8', 9)] + list(six())))


def nova():
    seed = {'entity': {'nova': {'n1': {'title': 'first'}, 'n2': {'nova_id': 'own', 'title': 'second'}}}}
    return DemoSDK.test(seed, None).Nova(None)


def made():
    sdk = DemoSDK.test({'entity': {}}, None)
    rec = sdk.Nova(None).create({'title': 'made'}, None).data_get()
    return sdk.Nova(None).load({'nova_id': rec.get('nova_id')}, None)


print('ownid-probe: ' + ','.join([
    title(lambda: nova().load({'nova_id': 'n1'}, None)),
    title(lambda: nova().load({'nova_id': 'own'}, None)),
    title(lambda: nova().update({'nova_id': 'n1', 'title': 'changed'}, None)),
    title(made),
]))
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
	record := func(res any) map[string]any {
		rec, _ := res.(map[string]any)
		if ent, ok := res.(sdk.Entity); ok {
			rec, _ = ent.Data().(map[string]any)
		}
		return rec
	}
	title := func(res any, err error) string {
		var se *sdk.DemoError
		if errors.As(err, &se) && se.NotFound() {
			return "missed"
		}
		if err != nil {
			t.Fatalf("the call failed: %v", err)
		}
		return fmt.Sprintf("%v", record(res)["title"])
	}

	out := []string{}
	for _, id := range []any{8, "8", 9} {
		seed := map[string]any{"entity": map[string]any{"badge": map[string]any{
			"7": map[string]any{"title": "seven"},
			"8": map[string]any{"title": "eight"},
		}}}
		out = append(out, title(sdk.TestSDK(seed, nil).Badge(nil).Load(map[string]any{"id": id}, nil)))
	}
	unseeded := sdk.TestSDK(map[string]any{"entity": map[string]any{}}, nil)
	six, err := unseeded.Finding(nil).Create(map[string]any{"id": 6, "title": "six"}, nil)
	if err != nil {
		t.Fatalf("create failed: %v", err)
	}
	kind := "text"
	if 6 == record(six)["id"] {
		kind = "number"
	}
	out = append(out, kind, title(unseeded.Finding(nil).Load(map[string]any{"id": 6}, nil)),
		title(unseeded.Finding(nil).Load(map[string]any{"id": "6"}, nil)))
	if _, err := unseeded.Finding(nil).Remove(map[string]any{"id": "6"}, nil); err != nil {
		t.Fatalf("remove failed: %v", err)
	}
	out = append(out, title(unseeded.Finding(nil).Load(map[string]any{"id": 6}, nil)))
	fmt.Println("numid-probe: " + strings.Join(out, ","))

	nova := func() *sdk.DemoSDK {
		return sdk.TestSDK(map[string]any{"entity": map[string]any{"nova": map[string]any{
			"n1": map[string]any{"title": "first"},
			"n2": map[string]any{"nova_id": "own", "title": "second"},
		}}}, nil)
	}
	made, err := unseeded.Nova(nil).Create(map[string]any{"title": "made"}, nil)
	if err != nil {
		t.Fatalf("create failed: %v", err)
	}
	fmt.Println("ownid-probe: " + strings.Join([]string{
		title(nova().Nova(nil).Load(map[string]any{"nova_id": "n1"}, nil)),
		title(nova().Nova(nil).Load(map[string]any{"nova_id": "own"}, nil)),
		title(nova().Nova(nil).Update(map[string]any{"nova_id": "n1", "title": "changed"}, nil)),
		title(unseeded.Nova(nil).Load(map[string]any{"nova_id": record(made)["nova_id"]}, nil)),
	}, ","))
}
`


const RB_PROBE = String.raw`
require_relative 'Demo_sdk'

def title
  yield.data_get['title']
rescue StandardError => e
  e.not_found? ? 'missed' : e.message
end

out = [8, '8', 9].map do |id|
  seed = { 'entity' => { 'badge' => { '7' => { 'title' => 'seven' }, '8' => { 'title' => 'eight' } } } }
  title { DemoSDK.test(seed, nil).Badge(nil).load({ 'id' => id }, nil) }
end
unseeded = DemoSDK.test({ 'entity' => {} }, nil)
six = unseeded.Finding(nil).create({ 'id' => 6, 'title' => 'six' }, nil).data_get
out << (6 == six['id'] ? 'number' : 'text')
out << title { unseeded.Finding(nil).load({ 'id' => 6 }, nil) }
out << title { unseeded.Finding(nil).load({ 'id' => '6' }, nil) }
unseeded.Finding(nil).remove({ 'id' => '6' }, nil)
out << title { unseeded.Finding(nil).load({ 'id' => 6 }, nil) }
puts 'numid-probe: ' + out.join(',')

nova = lambda do
  seed = { 'nova' => { 'n1' => { 'title' => 'first' }, 'n2' => { 'nova_id' => 'own', 'title' => 'second' } } }
  DemoSDK.test({ 'entity' => seed }, nil).Nova(nil)
end
made = unseeded.Nova(nil).create({ 'title' => 'made' }, nil).data_get
puts 'ownid-probe: ' + [
  title { nova.call.load({ 'nova_id' => 'n1' }, nil) },
  title { nova.call.load({ 'nova_id' => 'own' }, nil) },
  title { nova.call.update({ 'nova_id' => 'n1', 'title' => 'changed' }, nil) },
  title { unseeded.Nova(nil).load({ 'nova_id' => made['nova_id'] }, nil) }
].join(',')
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

$title = function (callable $found): string {
    try {
        return $found()->data_get()['title'];
    } catch (\Throwable $e) {
        return $e->notFound() ? 'missed' : $e->getMessage();
    }
};

$out = [];
foreach ([8, '8', 9] as $id) {
    $seed = ['entity' => ['badge' => ['7' => ['title' => 'seven'], '8' => ['title' => 'eight']]]];
    $out[] = $title(fn() => DemoSDK::test($seed, null)->Badge(null)->load(['id' => $id], null));
}
$unseeded = DemoSDK::test(['entity' => []], null);
$six = $unseeded->Finding(null)->create(['id' => 6, 'title' => 'six'], null)->data_get();
$out[] = 6 === $six['id'] ? 'number' : 'text';
$out[] = $title(fn() => $unseeded->Finding(null)->load(['id' => 6], null));
$out[] = $title(fn() => $unseeded->Finding(null)->load(['id' => '6'], null));
$unseeded->Finding(null)->remove(['id' => '6'], null);
$out[] = $title(fn() => $unseeded->Finding(null)->load(['id' => 6], null));
echo 'numid-probe: ' . implode(',', $out) . "\n";

$nova = fn() => DemoSDK::test(['entity' => ['nova' => [
    'n1' => ['title' => 'first'], 'n2' => ['nova_id' => 'own', 'title' => 'second'],
]]], null)->Nova(null);
$made = $unseeded->Nova(null)->create(['title' => 'made'], null)->data_get();
echo 'ownid-probe: ' . implode(',', [
    $title(fn() => $nova()->load(['nova_id' => 'n1'], null)),
    $title(fn() => $nova()->load(['nova_id' => 'own'], null)),
    $title(fn() => $nova()->update(['nova_id' => 'n1', 'title' => 'changed'], null)),
    $title(fn() => $unseeded->Nova(null)->load(['nova_id' => $made['nova_id'] ?? null], null)),
]) . "\n";
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use DemoSDK;

sub title {
  my ($found) = @_;
  my $title = eval { $found->()->data_get->{title} };
  return defined $title ? $title : $@->not_found ? 'missed' : "$@";
}

my @out;
for my $id (8, '8', 9) {
  my $seed = { entity => { badge => { 7 => { title => 'seven' }, 8 => { title => 'eight' } } } };
  push @out, title(sub { DemoSDK->test($seed, undef)->Badge(undef)->load({ id => $id }, undef) });
}
my $unseeded = DemoSDK->test({ entity => {} }, undef);
my $six = $unseeded->Finding(undef)->create({ id => 6, title => 'six' }, undef)->data_get;
push @out, Voxgig::Struct::T_number() & Voxgig::Struct::typify($six->{id}) ? 'number' : 'text';
push @out, title(sub { $unseeded->Finding(undef)->load({ id => 6 }, undef) });
push @out, title(sub { $unseeded->Finding(undef)->load({ id => '6' }, undef) });
$unseeded->Finding(undef)->remove({ id => '6' }, undef);
push @out, title(sub { $unseeded->Finding(undef)->load({ id => 6 }, undef) });
print 'numid-probe: ' . join(',', @out) . "\n";

sub nova {
  my $seed = { nova => { n1 => { title => 'first' }, n2 => { nova_id => 'own', title => 'second' } } };
  return DemoSDK->test({ entity => $seed }, undef)->Nova(undef);
}
my $made = $unseeded->Nova(undef)->create({ title => 'made' }, undef)->data_get;
print 'ownid-probe: ' . join(',',
  title(sub { nova()->load({ nova_id => 'n1' }, undef) }),
  title(sub { nova()->load({ nova_id => 'own' }, undef) }),
  title(sub { nova()->update({ nova_id => 'n1', title => 'changed' }, undef) }),
  title(sub { $unseeded->Nova(undef)->load({ nova_id => $made->{nova_id} }, undef) })) . "\n";
`


const LUA_PROBE = String.raw`
local sdk = require("demo_sdk")

local function title(ent, err)
  return err == nil and ent:data_get().title or err:not_found() and "missed" or tostring(err)
end

local out = {}
for _, id in ipairs({ 8, "8", 9 }) do
  local seed = { entity = { badge = { ["7"] = { title = "seven" }, ["8"] = { title = "eight" } } } }
  table.insert(out, title(sdk.test(seed, nil):Badge(nil):load({ id = id }, nil)))
end
local unseeded = sdk.test({ entity = {} }, nil)
local six = assert(unseeded:Finding(nil):create({ id = 6, title = "six" }, nil)):data_get()
table.insert(out, type(six.id) == "number" and "number" or "text")
table.insert(out, title(unseeded:Finding(nil):load({ id = 6 }, nil)))
table.insert(out, title(unseeded:Finding(nil):load({ id = "6" }, nil)))
assert(unseeded:Finding(nil):remove({ id = "6" }, nil))
table.insert(out, title(unseeded:Finding(nil):load({ id = 6 }, nil)))
print("numid-probe: " .. table.concat(out, ","))

local function nova()
  local seed = { nova = { n1 = { title = "first" }, n2 = { nova_id = "own", title = "second" } } }
  return sdk.test({ entity = seed }, nil):Nova(nil)
end
local made = assert(unseeded:Nova(nil):create({ title = "made" }, nil)):data_get()
print("ownid-probe: " .. table.concat({
  title(nova():load({ nova_id = "n1" }, nil)),
  title(nova():load({ nova_id = "own" }, nil)),
  title(nova():update({ nova_id = "n1", title = "changed" }, nil)),
  (title(unseeded:Nova(nil):load({ nova_id = made.nova_id }, nil))),
}, ","))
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
  static Map<String, Object> record(Object ent) {
    return (Map<String, Object>) ((Entity) ent).data();
  }

  static String title(java.util.function.Supplier<Object> found) {
    try {
      return String.valueOf(record(found.get()).get("title"));
    }
    catch (SdkError e) {
      return e.notFound() ? "missed" : e.getMessage();
    }
  }

  static DemoSDK nova() {
    return DemoSDK.testSDK(map("entity", map("nova",
        map("n1", map("title", "first"), "n2", map("nova_id", "own", "title", "second")))), null);
  }

  public static void main(String[] args) {
    List<String> out = new ArrayList<>();
    for (Object id : new Object[] { 8, "8", 9 }) {
      Map<String, Object> seed = map("entity", map("badge",
          map("7", map("title", "seven"), "8", map("title", "eight"))));
      out.add(title(() -> DemoSDK.testSDK(seed, null).badge(null).load(map("id", id), null)));
    }
    DemoSDK unseeded = DemoSDK.testSDK(map("entity", map()), null);
    Object six = record(unseeded.finding(null).create(map("id", 6, "title", "six"), null)).get("id");
    out.add(six instanceof Number ? "number" : "text");
    out.add(title(() -> unseeded.finding(null).load(map("id", 6), null)));
    out.add(title(() -> unseeded.finding(null).load(map("id", "6"), null)));
    unseeded.finding(null).remove(map("id", "6"), null);
    out.add(title(() -> unseeded.finding(null).load(map("id", 6), null)));
    System.out.println("numid-probe: " + String.join(",", out));

    Object made = record(unseeded.nova(null).create(map("title", "made"), null)).get("nova_id");
    System.out.println("ownid-probe: " + String.join(",", List.of(
        title(() -> nova().nova(null).load(map("nova_id", "n1"), null)),
        title(() -> nova().nova(null).load(map("nova_id", "own"), null)),
        title(() -> nova().nova(null).update(map("nova_id", "n1", "title", "changed"), null)),
        title(() -> unseeded.nova(null).load(map("nova_id", made), null)))));
  }
}
`


const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.Entity
import voxgig.demosdk.core.SdkError

class NumidProbe {
  private fun map(vararg pairs: Pair<String, Any?>) = linkedMapOf<String, Any?>(*pairs)

  private fun record(ent: Any?) = (ent as Entity).data() as Map<*, *>

  private fun title(found: () -> Any?): String =
    try {
      "" + record(found())["title"]
    } catch (e: SdkError) {
      if (e.notFound) "missed" else "" + e.message
    }

  @Test
  fun numidProbe() {
    val out = listOf<Any>(8, "8", 9).map { id ->
      val seed = map("entity" to map("badge" to map("7" to map("title" to "seven"), "8" to map("title" to "eight"))))
      title { DemoSDK.testSDK(seed, null).badge(null).load(map("id" to id), null) }
    }
    val unseeded = DemoSDK.testSDK(map("entity" to map()), null)
    val six = record(unseeded.finding(null).create(map("id" to 6, "title" to "six"), null))
    val find = { id: Any -> title { unseeded.finding(null).load(map("id" to id), null) } }
    val found = listOf(if (six["id"] is Number) "number" else "text", find(6), find("6"))
    unseeded.finding(null).remove(map("id" to "6"), null)
    println("numid-probe: " + (out + found + find(6)).joinToString(","))

    val nova = {
      DemoSDK.testSDK(map("entity" to map("nova" to map(
        "n1" to map("title" to "first"), "n2" to map("nova_id" to "own", "title" to "second")))), null).nova(null)
    }
    val made = record(unseeded.nova(null).create(map("title" to "made"), null))["nova_id"]
    println("ownid-probe: " + listOf(
      title { nova().load(map("nova_id" to "n1"), null) },
      title { nova().load(map("nova_id" to "own"), null) },
      title { nova().update(map("nova_id" to "n1", "title" to "changed"), null) },
      title { unseeded.nova(null).load(map("nova_id" to made), null) }).joinToString(","))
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

  private def record(ent: Any): JMap[String, Object] =
    ent.asInstanceOf[Entity].data().asInstanceOf[JMap[String, Object]]

  private def title(found: => Any): String =
    try String.valueOf(record(found).get("title"))
    catch {
      case e: SdkError => if (e.notFound) "missed" else String.valueOf(e.getMessage)
    }

  def main(args: Array[String]): Unit = {
    val out = Seq[Object](Integer.valueOf(8), "8", Integer.valueOf(9)).map { id =>
      val seed = map("entity" -> map("badge" -> map(
        "7" -> map("title" -> "seven"), "8" -> map("title" -> "eight"))))
      title(DemoSDK.testSDK(seed, null).badge(null).load(map("id" -> id), null))
    }
    val unseeded = DemoSDK.testSDK(map("entity" -> map()), null)
    val six = Integer.valueOf(6)
    val made6 = record(unseeded.finding(null).create(map("id" -> six, "title" -> "six"), null))
    def find(id: Object): String = title(unseeded.finding(null).load(map("id" -> id), null))
    val found = Seq(if (made6.get("id").isInstanceOf[Number]) "number" else "text", find(six), find("6"))
    unseeded.finding(null).remove(map("id" -> "6"), null)
    println("numid-probe: " + (out ++ found :+ find(six)).mkString(","))

    def nova = DemoSDK.testSDK(map("entity" -> map("nova" -> map(
      "n1" -> map("title" -> "first"), "n2" -> map("nova_id" -> "own", "title" -> "second")))), null).nova(null)
    val made = record(unseeded.nova(null).create(map("title" -> "made"), null)).get("nova_id")
    println("ownid-probe: " + Seq(
      title(nova.load(map("nova_id" -> "n1"), null)),
      title(nova.load(map("nova_id" -> "own"), null)),
      title(nova.update(map("nova_id" -> "n1", "title" -> "changed"), null)),
      title(unseeded.nova(null).load(map("nova_id" -> made), null))).mkString(","))
  }
}
`


const CSHARP_PROBE = String.raw`
using DemoSdk;

public static class NumidProbe
{
    static Dictionary<string, object?> Map(string key, object? val) =>
        new Dictionary<string, object?> { [key] = val };

    static Dictionary<string, object?>? Record(object? ent) =>
        ((IEntity)ent!).Data() as Dictionary<string, object?>;

    static string Title(Func<object?> found)
    {
        try
        {
            return Record(found())?["title"] + "";
        }
        catch (DemoError e)
        {
            return e.NotFound ? "missed" : e.Message;
        }
    }

    static DemoSDK Nova() => DemoSDK.TestSDK(Map("entity", Map("nova", new Dictionary<string, object?>
    {
        ["n1"] = Map("title", "first"),
        ["n2"] = new Dictionary<string, object?> { ["nova_id"] = "own", ["title"] = "second" },
    })), null);

    public static void Main()
    {
        var output = new List<string>();
        foreach (var id in new object[] { 8, "8", 9 })
        {
            var badges = new Dictionary<string, object?> { ["7"] = Map("title", "seven"), ["8"] = Map("title", "eight") };
            output.Add(Title(() =>
                DemoSDK.TestSDK(Map("entity", Map("badge", badges)), null).Badge().Load(Map("id", id), null)));
        }
        var unseeded = DemoSDK.TestSDK(Map("entity", new Dictionary<string, object?>()), null);
        string Find(object id) => Title(() => unseeded.Finding().Load(Map("id", id), null));
        var six = Record(unseeded.Finding().Create(
            new Dictionary<string, object?> { ["id"] = 6, ["title"] = "six" }, null));
        output.AddRange(new[] { six?["id"] is string ? "text" : "number", Find(6), Find("6") });
        unseeded.Finding().Remove(Map("id", "6"), null);
        output.Add(Find(6));
        Console.WriteLine("numid-probe: " + string.Join(",", output));

        var made = Record(unseeded.Nova().Create(Map("title", "made"), null))?.GetValueOrDefault("nova_id");
        var changed = new Dictionary<string, object?> { ["nova_id"] = "n1", ["title"] = "changed" };
        Console.WriteLine("ownid-probe: " + string.Join(",", new[]
        {
            Title(() => Nova().Nova().Load(Map("nova_id", "n1"), null)),
            Title(() => Nova().Nova().Load(Map("nova_id", "own"), null)),
            Title(() => Nova().Nova().Update(changed, null)),
            Title(() => unseeded.Nova().Load(Map("nova_id", made), null)),
        }));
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

  func title(_ found: () throws -> Value) throws -> String {
    do {
      return gp(try found(), "title").asString ?? ""
    } catch let e as DemoError {
      return e.notFound ? "missed" : e.code
    }
  }

  func testNumidProbe() throws {
    var out: [String] = []
    for id in [Value.int(8), Value.string("8"), Value.int(9)] {
      let badges = map([("7", .map(map([("title", .string("seven"))]))), ("8", .map(map([("title", .string("eight"))])))])
      let seed = map([("entity", .map(map([("badge", .map(badges))])))])
      out.append(try title {
        let ent = try DemoSDK.testSDK(seed, nil).Badge(nil)
        _ = try ent.load(map([("id", id)]), nil)
        return ent.data()
      })
    }
    let unseeded = try DemoSDK.testSDK(map([("entity", .map(VMap()))]), nil)
    let six = unseeded.Finding(nil)
    _ = try six.create(map([("id", .int(6)), ("title", .string("six"))]), nil)
    out.append(nil == gp(six.data(), "id").asString ? "number" : "text")
    let find = { (id: Value) throws -> String in
      try self.title {
        let ent = unseeded.Finding(nil)
        _ = try ent.load(self.map([("id", id)]), nil)
        return ent.data()
      }
    }
    out += [try find(.int(6)), try find(.string("6"))]
    _ = try unseeded.Finding(nil).remove(map([("id", .string("6"))]), nil)
    out.append(try find(.int(6)))
    print("numid-probe: " + out.joined(separator: ","))

    let first = map([("title", .string("first"))])
    let second = map([("nova_id", .string("own")), ("title", .string("second"))])
    let seed = map([("entity", .map(map([("nova", .map(map([("n1", .map(first)), ("n2", .map(second))])))])))])
    let load = { (sdk: DemoSDK, id: Value) throws -> Value in
      let ent = sdk.Nova(nil)
      _ = try ent.load(self.map([("nova_id", id)]), nil)
      return ent.data()
    }
    let made = unseeded.Nova(nil)
    _ = try made.create(map([("title", .string("made"))]), nil)
    let own = [
      try title { try load(try DemoSDK.testSDK(seed, nil), .string("n1")) },
      try title { try load(try DemoSDK.testSDK(seed, nil), .string("own")) },
      try title {
        let ent = try DemoSDK.testSDK(seed, nil).Nova(nil)
        _ = try ent.update(map([("nova_id", .string("n1")), ("title", .string("changed"))]), nil)
        return ent.data()
      },
      try title { try load(unseeded, gp(made.data(), "nova_id")) },
    ]
    print("ownid-probe: " + own.joined(separator: ","))
  }
}
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.NumidProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  defp title(found) do
    S.getprop(Demo.EntityBase.data_get(found.()), "title")
  rescue
    e in Demo.Error -> if Demo.Error.not_found?(e), do: "missed", else: e.code
  end

  defp nova do
    seed = S.jm(["n1", S.jm(["title", "first"]), "n2", S.jm(["nova_id", "own", "title", "second"])])
    Demo.nova(Demo.test(S.jm(["entity", S.jm(["nova", seed])]), nil))
  end

  test "numid probe" do
    out =
      for id <- [8, "8", 9] do
        badges = S.jm(["7", S.jm(["title", "seven"]), "8", S.jm(["title", "eight"])])
        sdk = Demo.test(S.jm(["entity", S.jm(["badge", badges])]), nil)
        title(fn -> Demo.Entity.Badge.load(Demo.badge(sdk), S.jm(["id", id])) end)
      end

    unseeded = Demo.test(S.jm(["entity", S.jm([])]), nil)
    six = Demo.Entity.Finding.create(Demo.finding(unseeded), S.jm(["id", 6, "title", "six"]))
    kind = if is_number(S.getprop(Demo.EntityBase.data_get(six), "id")), do: "number", else: "text"
    find = fn id -> title(fn -> Demo.Entity.Finding.load(Demo.finding(unseeded), S.jm(["id", id])) end) end
    found = [kind, find.(6), find.("6")]
    Demo.Entity.Finding.remove(Demo.finding(unseeded), S.jm(["id", "6"]))
    IO.puts("numid-probe: " <> Enum.join(out ++ found ++ [find.(6)], ","))

    made = Demo.Entity.Nova.create(Demo.nova(unseeded), S.jm(["title", "made"]))
    id = S.getprop(Demo.EntityBase.data_get(made), "nova_id")

    own = [
      title(fn -> Demo.Entity.Nova.load(nova(), S.jm(["nova_id", "n1"])) end),
      title(fn -> Demo.Entity.Nova.load(nova(), S.jm(["nova_id", "own"])) end),
      title(fn -> Demo.Entity.Nova.update(nova(), S.jm(["nova_id", "n1", "title", "changed"])) end),
      title(fn -> Demo.Entity.Nova.load(Demo.nova(unseeded), S.jm(["nova_id", id])) end)
    ]

    IO.puts("ownid-probe: " <> Enum.join(own, ","))
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[sdk.core :as core]
         '[voxgig.struct :as vs]
         '[clojure.string :as cstr]
         '[sdk.entity.badge :as e-badge]
         '[sdk.entity.finding :as e-finding]
         '[sdk.entity.nova :as e-nova])

(defn title [found]
  (try
    (vs/getprop ((:data-get (found))) "title")
    (catch clojure.lang.ExceptionInfo t
      (let [e (core/ex->sdk t)]
        (if (core/not-found? e) "missed" (core/err-code e))))))

(defn load-badge [id]
  (let [badges (vs/jm "7" (vs/jm "title" "seven") "8" (vs/jm "title" "eight"))
        sdk (api/test-sdk (vs/jm "entity" (vs/jm "badge" badges)) nil)]
    (e-badge/load (api/badge sdk nil) (vs/jm "id" id) nil)))

(let [unseeded (api/test-sdk (vs/jm "entity" (vs/jm)) nil)
      finding (fn [] (api/finding unseeded nil))
      find-id (fn [id] (title #(e-finding/load (finding) (vs/jm "id" id) nil)))
      seeded (mapv (fn [id] (title #(load-badge id))) [8 "8" 9])
      six ((:data-get (e-finding/create (finding) (vs/jm "id" 6 "title" "six") nil)))
      kind (if (number? (vs/getprop six "id")) "number" "text")
      found [kind (find-id 6) (find-id "6")]]
  (e-finding/remove (finding) (vs/jm "id" "6") nil)
  (println (str "numid-probe: " (cstr/join "," (concat seeded found [(find-id 6)])))))

(defn nova []
  (let [seed (vs/jm "n1" (vs/jm "title" "first") "n2" (vs/jm "nova_id" "own" "title" "second"))]
    (api/nova (api/test-sdk (vs/jm "entity" (vs/jm "nova" seed)) nil) nil)))

(let [unseeded (api/test-sdk (vs/jm "entity" (vs/jm)) nil)
      made ((:data-get (e-nova/create (api/nova unseeded nil) (vs/jm "title" "made") nil)))]
  (println (str "ownid-probe: " (cstr/join ","
    [(title #(e-nova/load (nova) (vs/jm "nova_id" "n1") nil))
     (title #(e-nova/load (nova) (vs/jm "nova_id" "own") nil))
     (title #(e-nova/update (nova) (vs/jm "nova_id" "n1" "title" "changed") nil))
     (title #(e-nova/load (api/nova unseeded nil) (vs/jm "nova_id" (vs/getprop made "nova_id")) nil))]))))
`


const RUST_PROBE = String.raw`
use demo_sdk::core::helpers::{getp, jo};
use demo_sdk::{test_sdk, DemoEntity, DemoError, DemoSDK, Entity, Value};
use std::rc::Rc;

fn title<E: Entity>(found: Result<Rc<E>, DemoError>) -> String {
    match found {
        Ok(ent) => getp(&ent.data(None), "title").as_str().unwrap_or("").to_string(),
        Err(e) if e.not_found() => "missed".to_string(),
        Err(e) => e.code.to_string(),
    }
}

fn nova_id(id: Value) -> Value {
    jo(vec![("nova_id", id)])
}

fn novas() -> Rc<DemoSDK> {
    let records = jo(vec![
        ("n1", jo(vec![("title", Value::str("first"))])),
        ("n2", jo(vec![("nova_id", Value::str("own")), ("title", Value::str("second"))])),
    ]);
    test_sdk(jo(vec![("entity", jo(vec![("nova", records)]))]), Value::Noval)
}

#[test]
fn numid_probe() {
    let mut out: Vec<String> = vec![];
    for id in [Value::Num(8.0), Value::str("8"), Value::Num(9.0)] {
        let badges = jo(vec![
            ("7", jo(vec![("title", Value::str("seven"))])),
            ("8", jo(vec![("title", Value::str("eight"))])),
        ]);
        let seed = jo(vec![("entity", jo(vec![("badge", badges)]))]);
        out.push(title(test_sdk(seed, Value::Noval).badge(Value::Noval).load(jo(vec![("id", id)]), Value::Noval)));
    }
    let unseeded = test_sdk(jo(vec![("entity", jo(vec![]))]), Value::Noval);
    let six = jo(vec![("id", Value::Num(6.0)), ("title", Value::str("six"))]);
    let made = unseeded.finding(Value::Noval).create(six, Value::Noval).expect("create failed");
    let text = getp(&made.data(None), "id").as_str().is_some();
    let find = |id: Value| title(unseeded.finding(Value::Noval).load(jo(vec![("id", id)]), Value::Noval));
    out.push(if text { "text" } else { "number" }.to_string());
    out.push(find(Value::Num(6.0)));
    out.push(find(Value::str("6")));
    let gone = unseeded.finding(Value::Noval).remove(jo(vec![("id", Value::str("6"))]), Value::Noval);
    gone.expect("remove failed");
    out.push(find(Value::Num(6.0)));
    println!("numid-probe: {}", out.join(","));

    let made = unseeded.nova(Value::Noval).create(jo(vec![("title", Value::str("made"))]), Value::Noval);
    let id = made.map(|ent| getp(&ent.data(None), "nova_id")).unwrap_or(Value::Noval);
    let changed = jo(vec![("nova_id", Value::str("n1")), ("title", Value::str("changed"))]);
    let own = [
        title(novas().nova(Value::Noval).load(nova_id(Value::str("n1")), Value::Noval)),
        title(novas().nova(Value::Noval).load(nova_id(Value::str("own")), Value::Noval)),
        title(novas().nova(Value::Noval).update(changed, Value::Noval)),
        title(unseeded.nova(Value::Noval).load(nova_id(id), Value::Noval)),
    ];
    println!("ownid-probe: {}", own.join(","));
}
`


const C_PROBE = String.raw`
#include "sdk.h"
#include "api.h"
#include <stdio.h>

static const char* title(Entity* e, PNError* err) {
  const char* found = err ? NULL : get_str(e->vt->data(e, NULL), "title");
  return err ? (pn_error_not_found(err) ? "missed" : err->code) : found ? found : "";
}

static Entity* nova(void) {
  voxgig_value* records = cmap(2, "n1", cmap(1, "title", v_str("first")),
    "n2", cmap(2, "nova_id", v_str("own"), "title", v_str("second")));
  return demo_nova(test_sdk(cmap(1, "entity", cmap(1, "nova", records)), NULL), NULL);
}

static const char* load_nova(Entity* e, voxgig_value* id) {
  PNError* err = NULL;
  e->vt->load(e, cmap(1, "nova_id", id), v_map(), &err);
  return title(e, err);
}

static const char* load_finding(DemoSDK* sdk, voxgig_value* id) {
  PNError* err = NULL;
  Entity* e = demo_finding(sdk, NULL);
  e->vt->load(e, cmap(1, "id", id), v_map(), &err);
  return title(e, err);
}

int main(void) {
  printf("numid-probe: ");
  for (int i = 0; i < 3; i++) {
    voxgig_value* seed = cmap(1, "entity", cmap(1, "badge", cmap(2,
      "7", cmap(1, "title", v_str("seven")), "8", cmap(1, "title", v_str("eight")))));
    Entity* e = demo_badge(test_sdk(seed, NULL), NULL);
    PNError* err = NULL;
    e->vt->load(e, cmap(1, "id", 0 == i ? v_int(8) : 1 == i ? v_str("8") : v_int(9)), v_map(), &err);
    printf("%s%s", 0 < i ? "," : "", title(e, err));
  }
  DemoSDK* unseeded = test_sdk(cmap(1, "entity", v_map()), NULL);
  PNError* err = NULL;
  Entity* six = demo_finding(unseeded, NULL);
  six->vt->create(six, cmap(2, "id", v_int(6), "title", v_str("six")), v_map(), &err);
  printf(",%s", err ? err->code : get_str(six->vt->data(six, NULL), "id") ? "text" : "number");
  printf(",%s", load_finding(unseeded, v_int(6)));
  printf(",%s", load_finding(unseeded, v_str("6")));
  six->vt->remove(six, cmap(1, "id", v_str("6")), v_map(), &err);
  printf(",%s\n", load_finding(unseeded, v_int(6)));

  printf("ownid-probe: %s,", load_nova(nova(), v_str("n1")));
  printf("%s,", load_nova(nova(), v_str("own")));

  Entity* e = nova();
  e->vt->update(e, cmap(2, "nova_id", v_str("n1"), "title", v_str("changed")), v_map(), &err);
  printf("%s,", title(e, err));

  err = NULL;
  Entity* made = demo_nova(unseeded, NULL);
  made->vt->create(made, cmap(1, "title", v_str("made")), v_map(), &err);
  const char* id = err ? NULL : get_str(made->vt->data(made, NULL), "nova_id");
  printf("%s\n", load_nova(demo_nova(unseeded, NULL), v_str(id ? id : "")));
  return 0;
}
`


const CPP_PROBE = String.raw`
#include <iostream>
#include <string>

#include "harness.hpp"

using namespace sdk;

static Value str(const std::string& text) { return Value(text); }

static std::string title(const std::function<SdkEntityPtr()>& found) {
  try {
    return as_str(getp(found()->data(), "title"));
  }
  catch (const SdkErrorPtr& e) {
    return e->notFound() ? std::string("missed") : e->code;
  }
}

int main() {
  std::string out;
  for (const Value& id : {Value(int64_t(8)), Value(std::string("8")), Value(int64_t(9))}) {
    Value badges = vmap({
      {"7", vmap({{"title", Value(std::string("seven"))}})},
      {"8", vmap({{"title", Value(std::string("eight"))}})},
    });
    auto client = DemoSDK::testSDK(vmap({{"entity", vmap({{"badge", badges}})}}), Value::undef());
    if (!out.empty()) out += ",";
    out += title([&] { return client->badge()->load(vmap({{"id", id}}), vmap()); });
  }
  auto unseeded = DemoSDK::testSDK(vmap({{"entity", vmap()}}), Value::undef());
  auto find = [&](const Value& id) {
    return "," + title([&] { return unseeded->finding()->load(vmap({{"id", id}}), vmap()); });
  };
  Value six = vmap({{"id", Value(int64_t(6))}, {"title", str("six")}});
  Value made6 = unseeded->finding()->create(six, vmap())->data();
  out += getp(made6, "id").is_string() ? ",text" : ",number";
  out += find(Value(int64_t(6)));
  out += find(str("6"));
  unseeded->finding()->remove(vmap({{"id", str("6")}}), vmap());
  out += find(Value(int64_t(6)));
  std::cout << "numid-probe: " << out << std::endl;

  Value records = vmap({
    {"n1", vmap({{"title", str("first")}})},
    {"n2", vmap({{"nova_id", str("own")}, {"title", str("second")}})},
  });
  auto seeded = DemoSDK::testSDK(vmap({{"entity", vmap({{"nova", records}})}}), Value::undef());
  Value made = unseeded->nova()->create(vmap({{"title", str("made")}}), vmap())->data();
  std::string own = title([&] { return seeded->nova()->load(vmap({{"nova_id", str("n1")}}), vmap()); });
  own += "," + title([&] { return seeded->nova()->load(vmap({{"nova_id", str("own")}}), vmap()); });
  own += "," + title([&] {
    return seeded->nova()->update(vmap({{"nova_id", str("n1")}, {"title", str("changed")}}), vmap());
  });
  own += "," + title([&] {
    return unseeded->nova()->load(vmap({{"nova_id", getp(made, "nova_id")}}), vmap());
  });
  std::cout << "ownid-probe: " << own << std::endl;
  return 0;
}
`


const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const Value = sdk.Value;

fn title(found: anytype) []const u8 {
    return switch (found) {
        .ok => |ent| h.scalar_str(h.getp(ent.asEntity().data(null), "title")),
        .err => |e| if (e.not_found()) "missed" else e.code,
    };
}

fn testSdk(seed: Value) *sdk.SDK {
    return sdk.test_sdk(h.jo(&.{.{ "entity", seed }}), Value{ .null = {} });
}

fn novas() Value {
    return h.jo(&.{.{ "nova", h.jo(&.{
        .{ "n1", h.jo(&.{.{ "title", h.vstr("first") }}) },
        .{ "n2", h.jo(&.{ .{ "nova_id", h.vstr("own") }, .{ "title", h.vstr("second") } }) },
    }) }});
}

test "numid probe" {
    const none = Value{ .null = {} };
    var out: std.ArrayList([]const u8) = .empty;
    for ([_]Value{ h.vnum(8), h.vstr("8"), h.vnum(9) }) |id| {
        const badges = h.jo(&.{
            .{ "7", h.jo(&.{.{ "title", h.vstr("seven") }}) },
            .{ "8", h.jo(&.{.{ "title", h.vstr("eight") }}) },
        });
        const client = testSdk(h.jo(&.{.{ "badge", badges }}));
        out.append(h.A(), title(client.badge(none).load(h.jo(&.{.{ "id", id }}), h.omap()))) catch unreachable;
    }
    const unseeded = testSdk(h.omap());
    const six = h.jo(&.{ .{ "id", h.vnum(6) }, .{ "title", h.vstr("six") } });
    out.append(h.A(), switch (unseeded.finding(none).create(six, h.omap())) {
        .ok => |ent| if (h.getp(ent.asEntity().data(null), "id") == .string) "text" else "number",
        .err => |e| e.code,
    }) catch unreachable;
    for ([_]Value{ h.vnum(6), h.vstr("6") }) |id| {
        out.append(h.A(), title(unseeded.finding(none).load(h.jo(&.{.{ "id", id }}), h.omap()))) catch unreachable;
    }
    _ = unseeded.finding(none).remove(h.jo(&.{.{ "id", h.vstr("6") }}), h.omap());
    out.append(h.A(), title(unseeded.finding(none).load(h.jo(&.{.{ "id", h.vnum(6) }}), h.omap()))) catch unreachable;
    const joined = std.mem.join(h.A(), ",", out.items) catch unreachable;
    std.debug.print("numid-probe: {s}\n", .{joined});

    const made = switch (unseeded.nova(none).create(h.jo(&.{.{ "title", h.vstr("made") }}), h.omap())) {
        .ok => |ent| h.getp(ent.asEntity().data(null), "nova_id"),
        .err => none,
    };
    const changed = h.jo(&.{ .{ "nova_id", h.vstr("n1") }, .{ "title", h.vstr("changed") } });
    std.debug.print("ownid-probe: {s},{s},{s},{s}\n", .{
        title(testSdk(novas()).nova(none).load(h.jo(&.{.{ "nova_id", h.vstr("n1") }}), h.omap())),
        title(testSdk(novas()).nova(none).load(h.jo(&.{.{ "nova_id", h.vstr("own") }}), h.omap())),
        title(testSdk(novas()).nova(none).update(changed, h.omap())),
        title(unseeded.nova(none).load(h.jo(&.{.{ "nova_id", made }}), h.omap())),
    });
}
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let title (found : unit -> entity_obj) : string =
  match found () with
  | ent -> (match getp (ent.e_data_get ()) "title" with Str s -> s | _ -> "")
  | exception Sdk_error_exc e -> if Sdk_error.not_found e then "missed" else Sdk_error.code e

let () =
  let load_badge id () =
    let badges = jo [("7", jo [("title", Str "seven")]); ("8", jo [("title", Str "eight")])] in
    let client = Sdk_client.test_with (jo [("entity", jo [("badge", badges)])]) Noval in
    (Sdk_client.badge client Noval).e_load (jo [("id", id)]) (empty_map ()) in
  let seeded = List.map (fun id -> title (load_badge id)) [vint_of 8; Str "8"; vint_of 9] in
  let unseeded = Sdk_client.test_with (jo [("entity", empty_map ())]) Noval in
  let finding () = Sdk_client.finding unseeded Noval in
  let find id = title (fun () -> (finding ()).e_load (jo [("id", id)]) (empty_map ())) in
  let six = (finding ()).e_create (jo [("id", vint_of 6); ("title", Str "six")]) (empty_map ()) in
  let kind = match getp (six.e_data_get ()) "id" with Str _ -> "text" | _ -> "number" in
  let found = [kind; find (vint_of 6); find (Str "6")] in
  ignore ((finding ()).e_remove (jo [("id", Str "6")]) (empty_map ()));
  Printf.printf "numid-probe: %s\n%!" (String.concat "," (seeded @ found @ [find (vint_of 6)]))

let () =
  let nova () =
    let records = jo [("n1", jo [("title", Str "first")]);
                      ("n2", jo [("nova_id", Str "own"); ("title", Str "second")])] in
    Sdk_client.nova (Sdk_client.test_with (jo [("entity", jo [("nova", records)])]) Noval) Noval in
  let unseeded = Sdk_client.test_with (jo [("entity", empty_map ())]) Noval in
  let made = (Sdk_client.nova unseeded Noval).e_create (jo [("title", Str "made")]) (empty_map ()) in
  let id = getp (made.e_data_get ()) "nova_id" in
  Printf.printf "ownid-probe: %s\n%!" (String.concat "," [
    title (fun () -> (nova ()).e_load (jo [("nova_id", Str "n1")]) (empty_map ()));
    title (fun () -> (nova ()).e_load (jo [("nova_id", Str "own")]) (empty_map ()));
    title (fun () -> (nova ()).e_update (jo [("nova_id", Str "n1"); ("title", Str "changed")]) (empty_map ()));
    title (fun () -> (Sdk_client.nova unseeded Noval).e_load (jo [("nova_id", id)]) (empty_map ()))])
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
  OWNID_EXPECT,
  numidLoaded,
  ownidFound,
}
