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
    v1: { shelf_id: 'a', tags: ['x', 'y'], box: { codes: ['p'], name: 'n' } },
    v2: { shelf_id: 'b' },
    v3: {},
  },
  ticket: { t1: {} },
}

// The ids of: that search; the same, with the engine held by the entity; the
// volumes of shelf b; the one loaded by shelf c; the one updated by shelf b;
// and the volumes left once it is removed. Then the answers to calls that name
// an action: that search; what v1 holds once it is lent, scanned and unlocked,
// with the size of each list, which a call replaces; and t1, once assigned.
const REQD_EXPECT = 's1 s1 v2,v3 v3 v2 v1,v3 s1 a/ann/7//1u/0n t1'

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
  out.push(ids(await sdk.Search().list({ engine: 'google', q: 'coffee', $action: 'recent' })))
  await sdk.Volume().update({ id: 'v1', reader: 'ann', box: { codes: [] }, $action: 'lend' })
  await sdk.Volume().create({ id: 'v1', page: '7', tags: ['u'], $action: 'scan' })
  await sdk.Volume().remove({ id: 'v1', $action: 'lock' })
  const v1 = (await sdk.Volume().load({ id: 'v1' })).data()
  out.push(['shelf_id', 'reader', 'page', '$action'].map((name) => v1[name] ?? '').join('/') +
    '/' + v1.tags.length + v1.tags[0] + '/' + v1.box.codes.length + v1.box.name)
  out.push((await sdk.Ticket().update({ id: 't1', reader_id: 'r1', $action: 'assign' })).data().id)
  console.log('reqd-probe: ' + out.join(' '))
})()
`


const PY_PROBE = String.raw`
from demo_sdk import DemoSDK

sdk = DemoSDK.test({'entity': {'search': {
    's1': {'engine': 'google', 'q': 'coffee'},
    's2': {'engine': 'google', 'q': 'tea'},
    's3': {'engine': 'bing', 'q': 'coffee'}},
    'volume': {'v1': {'shelf_id': 'a', 'tags': ['x', 'y'], 'box': {'codes': ['p'], 'name': 'n'}},
               'v2': {'shelf_id': 'b'}, 'v3': {}},
    'ticket': {'t1': {}}}}, None)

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
out.append(ids(sdk.Search(None).list({'engine': 'google', 'q': 'coffee', '$action': 'recent'}, None)))
sdk.Volume(None).update({'id': 'v1', 'reader': 'ann', 'box': {'codes': []}, '$action': 'lend'}, None)
sdk.Volume(None).create({'id': 'v1', 'page': '7', 'tags': ['u'], '$action': 'scan'}, None)
sdk.Volume(None).remove({'id': 'v1', '$action': 'lock'}, None)
v1 = sdk.Volume(None).load({'id': 'v1'}, None).data_get()
out.append('/'.join(str(v1.get(name, '')) for name in ('shelf_id', 'reader', 'page', '$action')) +
           f"/{len(v1['tags'])}{v1['tags'][0]}/{len(v1['box']['codes'])}{v1['box']['name']}")
out.append(ids([sdk.Ticket(None).update({'id': 't1', 'reader_id': 'r1', '$action': 'assign'}, None)]))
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
			"v1": map[string]any{"shelf_id": "a", "tags": []any{"x", "y"},
				"box": map[string]any{"codes": []any{"p"}, "name": "n"}},
			"v2": map[string]any{"shelf_id": "b"},
			"v3": map[string]any{},
		},
		"ticket": map[string]any{"t1": map[string]any{}},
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
	add(client.Search(nil).List(map[string]any{"engine": "google", "q": "coffee", "$action": "recent"}, nil))
	lend := map[string]any{"id": "v1", "reader": "ann", "box": map[string]any{"codes": []any{}}, "$action": "lend"}
	if _, err := client.Volume(nil).Update(lend, nil); err != nil {
		t.Fatalf("lend failed: %v", err)
	}
	scan := map[string]any{"id": "v1", "page": "7", "tags": []any{"u"}, "$action": "scan"}
	if _, err := client.Volume(nil).Create(scan, nil); err != nil {
		t.Fatalf("scan failed: %v", err)
	}
	if _, err := client.Volume(nil).Remove(map[string]any{"id": "v1", "$action": "lock"}, nil); err != nil {
		t.Fatalf("lock failed: %v", err)
	}
	found, err := client.Volume(nil).Load(map[string]any{"id": "v1"}, nil)
	if err != nil {
		t.Fatalf("load failed: %v", err)
	}
	v1, _ := found.(sdk.Entity).Data().(map[string]any)
	kept := []string{}
	for _, name := range []string{"shelf_id", "reader", "page", "$action"} {
		text, _ := v1[name].(string)
		kept = append(kept, text)
	}
	tags, _ := v1["tags"].([]any)
	box, _ := v1["box"].(map[string]any)
	codes, _ := box["codes"].([]any)
	kept = append(kept, fmt.Sprintf("%d%v", len(tags), tags[0]), fmt.Sprintf("%d%v", len(codes), box["name"]))
	out = append(out, strings.Join(kept, "/"))
	add(client.Ticket(nil).Update(map[string]any{"id": "t1", "reader_id": "r1", "$action": "assign"}, nil))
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
  'volume' => { 'v1' => { 'shelf_id' => 'a', 'tags' => %w[x y], 'box' => { 'codes' => ['p'], 'name' => 'n' } },
                'v2' => { 'shelf_id' => 'b' }, 'v3' => {} },
  'ticket' => { 't1' => {} },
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
out << ids.(sdk.Search(nil).list({ 'engine' => 'google', 'q' => 'coffee', '$action' => 'recent' }, nil))
sdk.Volume(nil).update({ 'id' => 'v1', 'reader' => 'ann', 'box' => { 'codes' => [] }, '$action' => 'lend' }, nil)
sdk.Volume(nil).create({ 'id' => 'v1', 'page' => '7', 'tags' => ['u'], '$action' => 'scan' }, nil)
sdk.Volume(nil).remove({ 'id' => 'v1', '$action' => 'lock' }, nil)
v1 = sdk.Volume(nil).load({ 'id' => 'v1' }, nil).data_get
box = v1['box']
out << (['shelf_id', 'reader', 'page', '$action'].map { |name| v1[name].to_s } +
        ["#{v1['tags'].size}#{v1['tags'][0]}", "#{box['codes'].size}#{box['name']}"]).join('/')
out << ids.([sdk.Ticket(nil).update({ 'id' => 't1', 'reader_id' => 'r1', '$action' => 'assign' }, nil)])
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
    'volume' => ['v1' => ['shelf_id' => 'a', 'tags' => ['x', 'y'], 'box' => ['codes' => ['p'], 'name' => 'n']],
        'v2' => ['shelf_id' => 'b'], 'v3' => []],
    'ticket' => ['t1' => []],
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
$out[] = $ids($sdk->Search(null)->list(['engine' => 'google', 'q' => 'coffee', '$action' => 'recent'], null));
$sdk->Volume([])->update(['id' => 'v1', 'reader' => 'ann', 'box' => ['codes' => []], '$action' => 'lend'], null);
$sdk->Volume([])->create(['id' => 'v1', 'page' => '7', 'tags' => ['u'], '$action' => 'scan'], null);
$sdk->Volume([])->remove(['id' => 'v1', '$action' => 'lock'], null);
$v1 = $sdk->Volume([])->load(['id' => 'v1'], null)->data_get();
$out[] = implode('/', array_map(fn($name) => (string) ($v1[$name] ?? ''), ['shelf_id', 'reader', 'page', '$action']))
    . '/' . count($v1['tags']) . $v1['tags'][0] . '/' . count($v1['box']['codes']) . $v1['box']['name'];
$out[] = $ids([$sdk->Ticket([])->update(['id' => 't1', 'reader_id' => 'r1', '$action' => 'assign'], null)]);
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
  volume => { v1 => { shelf_id => 'a', tags => ['x', 'y'], box => { codes => ['p'], name => 'n' } },
    v2 => { shelf_id => 'b' }, v3 => {} },
  ticket => { t1 => {} },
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
push @out, ids(@{ $sdk->Search(undef)->list({ engine => 'google', q => 'coffee', '$action' => 'recent' }, undef) });
$sdk->Volume(undef)->update({ id => 'v1', reader => 'ann', box => { codes => [] }, '$action' => 'lend' }, undef);
$sdk->Volume(undef)->create({ id => 'v1', page => '7', tags => ['u'], '$action' => 'scan' }, undef);
$sdk->Volume(undef)->remove({ id => 'v1', '$action' => 'lock' }, undef);
my $v1 = $sdk->Volume(undef)->load({ id => 'v1' }, undef)->data_get;
push @out, join('/', (map { $v1->{$_} // '' } ('shelf_id', 'reader', 'page', '$action')),
  scalar(@{ $v1->{tags} }) . $v1->{tags}[0], scalar(@{ $v1->{box}{codes} }) . $v1->{box}{name});
push @out, ids($sdk->Ticket(undef)->update({ id => 't1', reader_id => 'r1', '$action' => 'assign' }, undef));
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
  volume = { v1 = { shelf_id = "a", tags = { "x", "y" }, box = { codes = { "p" }, name = "n" } },
    v2 = { shelf_id = "b" }, v3 = {} },
  ticket = { t1 = {} },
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
add(assert(sdk:Search(nil):list({ engine = "google", q = "coffee", ["$action"] = "recent" }, nil)))
assert(sdk:Volume({}):update({ id = "v1", reader = "ann", box = { codes = {} }, ["$action"] = "lend" }, nil))
assert(sdk:Volume({}):create({ id = "v1", page = "7", tags = { "u" }, ["$action"] = "scan" }, nil))
assert(sdk:Volume({}):remove({ id = "v1", ["$action"] = "lock" }, nil))
local v1 = assert(sdk:Volume({}):load({ id = "v1" }, nil)):data_get()
local kept = {}
for i, name in ipairs({ "shelf_id", "reader", "page", "$action" }) do
  kept[i] = tostring(v1[name] or "")
end
table.insert(kept, #v1.tags .. v1.tags[1])
table.insert(kept, #v1.box.codes .. v1.box.name)
table.insert(out, table.concat(kept, "/"))
add({ (assert(sdk:Ticket({}):update({ id = "t1", reader_id = "r1", ["$action"] = "assign" }, nil))) })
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
        "volume", map("v1", map("shelf_id", "a", "tags", new ArrayList<>(List.of("x", "y")),
            "box", map("codes", new ArrayList<>(List.of("p")), "name", "n")),
          "v2", map("shelf_id", "b"), "v3", map()),
        "ticket", map("t1", map()))), null);
    add(sdk.search(null).list(map("engine", "google", "q", "coffee"), null));
    var held = sdk.search(null);
    held.match(map("engine", "google"));
    add(held.list(map("q", "coffee"), null));
    add(sdk.volume(null).list(map("shelf_id", "b"), null));
    add(sdk.volume(null).load(map("shelf_id", "c"), null));
    add(sdk.volume(null).update(map("shelf_id", "b", "title", "new"), null));
    sdk.volume(null).remove(map("shelf_id", "b"), null);
    add(sdk.volume(null).list(map(), null));
    add(sdk.search(null).list(map("engine", "google", "q", "coffee", "$action", "recent"), null));
    sdk.volume(null).update(
        map("id", "v1", "reader", "ann", "box", map("codes", List.of()), "$action", "lend"), null);
    sdk.volume(null).create(map("id", "v1", "page", "7", "tags", List.of("u"), "$action", "scan"), null);
    sdk.volume(null).remove(map("id", "v1", "$action", "lock"), null);
    Map<?, ?> v1 = (Map<?, ?>) ((Entity) sdk.volume(null).load(map("id", "v1"), null)).data();
    List<String> kept = new ArrayList<>();
    for (String name : List.of("shelf_id", "reader", "page", "$action")) {
      kept.add(null == v1.get(name) ? "" : String.valueOf(v1.get(name)));
    }
    List<?> tags = (List<?>) v1.get("tags");
    Map<?, ?> box = (Map<?, ?>) v1.get("box");
    kept.add(tags.size() + "" + tags.get(0));
    kept.add(((List<?>) box.get("codes")).size() + "" + box.get("name"));
    out.add(String.join("/", kept));
    add(sdk.ticket(null).update(map("id", "t1", "reader_id", "r1", "$action", "assign"), null));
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
      "volume" to map(
        "v1" to map("shelf_id" to "a", "tags" to mutableListOf("x", "y"),
          "box" to map("codes" to mutableListOf("p"), "name" to "n")),
        "v2" to map("shelf_id" to "b"), "v3" to map()),
      "ticket" to map("t1" to map()))), null)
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
    val action = '$' + "action"
    out.add(ids(sdk.search(null).list(map("engine" to "google", "q" to "coffee", action to "recent"), null)))
    val lend = map("id" to "v1", "reader" to "ann", "box" to map("codes" to listOf<Any?>()), action to "lend")
    sdk.volume(null).update(lend, null)
    sdk.volume(null).create(map("id" to "v1", "page" to "7", "tags" to listOf("u"), action to "scan"), null)
    sdk.volume(null).remove(map("id" to "v1", action to "lock"), null)
    val v1 = (sdk.volume(null).load(map("id" to "v1"), null) as Entity).data() as Map<*, *>
    val tags = v1["tags"] as List<*>
    val box = v1["box"] as Map<*, *>
    out.add(listOf("shelf_id", "reader", "page", action).joinToString("/") { "" + (v1[it] ?: "") } +
      "/" + tags.size + tags[0] + "/" + (box["codes"] as List<*>).size + box["name"])
    out.add(ids(sdk.ticket(null).update(map("id" to "t1", "reader_id" to "r1", action to "assign"), null)))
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

  private def list(items: Object*): JList[Object] = {
    val out = new ArrayList[Object]()
    items.foreach(out.add(_))
    out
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
        "v1" -> map("shelf_id" -> "a", "tags" -> list("x", "y"), "box" -> map("codes" -> list("p"), "name" -> "n")),
        "v2" -> map("shelf_id" -> "b"), "v3" -> map()),
      "ticket" -> map("t1" -> map()))), null)
    val held = sdk.search(null)
    held.matchArgs(map("engine" -> "google"))
    val out = Seq(
      ids(sdk.search(null).list(map("engine" -> "google", "q" -> "coffee"), null)),
      ids(held.list(map("q" -> "coffee"), null)),
      ids(sdk.volume(null).list(map("shelf_id" -> "b"), null)),
      ids(sdk.volume(null).load(map("shelf_id" -> "c"), null)),
      ids(sdk.volume(null).update(map("shelf_id" -> "b", "title" -> "new"), null)))
    sdk.volume(null).remove(map("shelf_id" -> "b"), null)
    val left = ids(sdk.volume(null).list(map(), null))
    val recent = ids(sdk.search(null).list(map("engine" -> "google", "q" -> "coffee", "$action" -> "recent"), null))
    val lend = map("id" -> "v1", "reader" -> "ann", "box" -> map("codes" -> list()), "$action" -> "lend")
    sdk.volume(null).update(lend, null)
    sdk.volume(null).create(map("id" -> "v1", "page" -> "7", "tags" -> list("u"), "$action" -> "scan"), null)
    sdk.volume(null).remove(map("id" -> "v1", "$action" -> "lock"), null)
    val v1 = sdk.volume(null).load(map("id" -> "v1"), null).asInstanceOf[Entity].data()
      .asInstanceOf[JMap[String, Object]]
    val tags = v1.get("tags").asInstanceOf[JList[Object]]
    val box = v1.get("box").asInstanceOf[JMap[String, Object]]
    val codes = box.get("codes").asInstanceOf[JList[Object]]
    val kept = Seq("shelf_id", "reader", "page", "$action")
      .map(name => Option(v1.get(name)).fold("")(String.valueOf(_)))
      .appended("" + tags.size + tags.get(0)).appended("" + codes.size + box.get("name")).mkString("/")
    val assigned = ids(sdk.ticket(null).update(map("id" -> "t1", "reader_id" -> "r1", "$action" -> "assign"), null))
    println("reqd-probe: " + (out ++ Seq(left, recent, kept, assigned)).mkString(" "))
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
            ("volume", Map(
                ("v1", Map(("shelf_id", "a"), ("tags", new List<object?> { "x", "y" }),
                    ("box", Map(("codes", new List<object?> { "p" }), ("name", "n"))))),
                ("v2", Map(("shelf_id", "b"))), ("v3", Map()))),
            ("ticket", Map(("t1", Map())))))), null);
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
        output.Add(Ids(sdk.Search().List(Map(("engine", "google"), ("q", "coffee"), ("$action", "recent")), null)));
        var lent = Map(("codes", new List<object?>()));
        sdk.Volume().Update(Map(("id", "v1"), ("reader", "ann"), ("box", lent), ("$action", "lend")), null);
        var scanned = new List<object?> { "u" };
        sdk.Volume().Create(Map(("id", "v1"), ("page", "7"), ("tags", scanned), ("$action", "scan")), null);
        sdk.Volume().Remove(Map(("id", "v1"), ("$action", "lock")), null);
        var v1 = (Dictionary<string, object?>)((IEntity)sdk.Volume().Load(Map(("id", "v1")), null)!).Data()!;
        var tags = (List<object?>)v1["tags"]!;
        var box = (Dictionary<string, object?>)v1["box"]!;
        output.Add(string.Join("/", new[] { "shelf_id", "reader", "page", "$action" }
            .Select(name => v1.GetValueOrDefault(name) + "")
            .Append("" + tags.Count + tags[0]).Append("" + ((List<object?>)box["codes"]!).Count + box["name"])));
        output.Add(Ids(sdk.Ticket().Update(Map(("id", "t1"), ("reader_id", "r1"), ("$action", "assign")), null)));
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

  func list(_ items: [String]) -> Value {
    return .list(VList(items.map { Value.string($0) }))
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
      ("v1", .map(map([
        ("shelf_id", .string("a")), ("tags", list(["x", "y"])),
        ("box", .map(map([("codes", list(["p"])), ("name", .string("n"))]))),
      ]))),
      ("v2", .map(texts([("shelf_id", "b")]))), ("v3", .map(VMap())),
    ])
    let sdk = try DemoSDK.testSDK(
      map([("entity", .map(map([
        ("search", .map(searches)), ("volume", .map(volumes)), ("ticket", .map(map([("t1", .map(VMap()))]))),
      ])))]), nil)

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
    out.append(ids(try sdk.Search(nil).list(
      texts([("engine", "google"), ("q", "coffee"), ("$action", "recent")]), nil)))
    let lend = texts([("id", "v1"), ("reader", "ann"), ("$action", "lend")])
    lend.entries["box"] = .map(map([("codes", list([]))]))
    _ = try sdk.Volume(nil).update(lend, nil)
    let scan = texts([("id", "v1"), ("page", "7"), ("$action", "scan")])
    scan.entries["tags"] = list(["u"])
    _ = try sdk.Volume(nil).create(scan, nil)
    _ = try sdk.Volume(nil).remove(texts([("id", "v1"), ("$action", "lock")]), nil)
    let v1 = sdk.Volume(nil)
    _ = try v1.load(texts([("id", "v1")]), nil)
    let names: [String] = ["shelf_id", "reader", "page", "$action"]
    let tags = gp(v1.data(), "tags").asList?.items ?? []
    let box = gp(v1.data(), "box")
    let codes = gp(box, "codes").asList?.items ?? []
    let lists = ["\(tags.count)" + (tags.first?.asString ?? ""), "\(codes.count)" + (gp(box, "name").asString ?? "")]
    out.append((names.map { gp(v1.data(), $0).asString ?? "" } + lists).joined(separator: "/"))
    let ticket = sdk.Ticket(nil)
    _ = try ticket.update(texts([("id", "t1"), ("reader_id", "r1"), ("$action", "assign")]), nil)
    out.append(gp(ticket.data(), "id").asString ?? "")
    print("reqd-probe: " + out.joined(separator: " "))
  }
}
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.ReqdProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S
  alias Demo.Entity.{Search, Ticket, Volume}

  defp text(ent, name), do: "#{S.getprop(Demo.EntityBase.data_get(ent), name)}"

  defp id(ent), do: text(ent, "id")

  defp ids(listed) do
    found = for i <- 0..(S.size(listed) - 1)//1, do: id(S.getelem(listed, i))
    found |> Enum.sort() |> Enum.join(",")
  end

  test "reqd probe" do
    rec = fn engine, q -> S.jm(["engine", engine, "q", q]) end
    searches = S.jm(["s1", rec.("google", "coffee"), "s2", rec.("google", "tea"), "s3", rec.("bing", "coffee")])
    box = S.jm(["codes", S.jt(["p"]), "name", "n"])
    first = S.jm(["shelf_id", "a", "tags", S.jt(["x", "y"]), "box", box])
    volumes = S.jm(["v1", first, "v2", S.jm(["shelf_id", "b"]), "v3", S.jm([])])
    tickets = S.jm(["t1", S.jm([])])
    sdk = Demo.test(S.jm(["entity", S.jm(["search", searches, "volume", volumes, "ticket", tickets])]), nil)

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

    recent = S.jm(["engine", "google", "q", "coffee", "$action", "recent"])
    lent = S.jm(["codes", S.jt([])])
    Volume.update(Demo.volume(sdk), S.jm(["id", "v1", "reader", "ann", "box", lent, "$action", "lend"]))
    Volume.create(Demo.volume(sdk), S.jm(["id", "v1", "page", "7", "tags", S.jt(["u"]), "$action", "scan"]))
    Volume.remove(Demo.volume(sdk), S.jm(["id", "v1", "$action", "lock"]))
    v1 = Volume.load(Demo.volume(sdk), S.jm(["id", "v1"]))
    data = Demo.EntityBase.data_get(v1)
    {tags, held_box} = {S.getprop(data, "tags"), S.getprop(data, "box")}
    codes = S.size(S.getprop(held_box, "codes"))
    lists = ["#{S.size(tags)}#{S.getelem(tags, 0)}", "#{codes}#{S.getprop(held_box, "name")}"]
    kept = Enum.join(Enum.map(["shelf_id", "reader", "page", "$action"], &text(v1, &1)) ++ lists, "/")
    assign = S.jm(["id", "t1", "reader_id", "r1", "$action", "assign"])

    acted = [ids(Search.list(Demo.search(sdk), recent)), kept, id(Ticket.update(Demo.ticket(sdk), assign))]
    IO.puts("reqd-probe: " <> Enum.join(found ++ [left] ++ acted, " "))
  end
end
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[voxgig.struct :as vs]
         '[clojure.string :as cstr]
         '[sdk.entity.search :as e-search]
         '[sdk.entity.ticket :as e-ticket]
         '[sdk.entity.volume :as e-volume])

(defn rec [engine q] (vs/jm "engine" engine "q" q))

(defn text [ent name] (str (vs/getprop ((:data-get ent)) name)))

(defn id [ent] (text ent "id"))

(defn ids [listed] (cstr/join "," (sort (map id listed))))

(def sdk (api/test-sdk
          (vs/jm "entity" (vs/jm
            "search" (vs/jm "s1" (rec "google" "coffee") "s2" (rec "google" "tea") "s3" (rec "bing" "coffee"))
            "volume" (vs/jm "v1" (vs/jm "shelf_id" "a" "tags" (vs/jt "x" "y")
                                        "box" (vs/jm "codes" (vs/jt "p") "name" "n"))
                            "v2" (vs/jm "shelf_id" "b") "v3" (vs/jm))
            "ticket" (vs/jm "t1" (vs/jm))))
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
  (let [left (ids (e-volume/list (volume) (vs/jm) nil))
        recent (vs/jm "engine" "google" "q" "coffee" "$action" "recent")
        lend (vs/jm "id" "v1" "reader" "ann" "box" (vs/jm "codes" (vs/jt)) "$action" "lend")
        _ (e-volume/update (volume) lend nil)
        _ (e-volume/create (volume) (vs/jm "id" "v1" "page" "7" "tags" (vs/jt "u") "$action" "scan") nil)
        _ (e-volume/remove (volume) (vs/jm "id" "v1" "$action" "lock") nil)
        v1 (e-volume/load (volume) (vs/jm "id" "v1") nil)
        tags (vs/getprop ((:data-get v1)) "tags")
        box (vs/getprop ((:data-get v1)) "box")
        lists [(str (vs/size tags) (vs/getelem tags 0))
               (str (vs/size (vs/getprop box "codes")) (vs/getprop box "name"))]
        kept (cstr/join "/" (concat (map #(text v1 %) ["shelf_id" "reader" "page" "$action"]) lists))
        assign (vs/jm "id" "t1" "reader_id" "r1" "$action" "assign")
        acted [(ids (e-search/list (api/search sdk nil) recent nil)) kept
               (id (e-ticket/update (api/ticket sdk nil) assign nil))]]
    (println (str "reqd-probe: " (cstr/join " " (concat found [left] acted))))))
`


const RUST_PROBE = String.raw`
use demo_sdk::core::helpers::{getp, jo, setp};
use demo_sdk::{test_sdk, DemoEntity, Entity, Value};
use std::rc::Rc;

fn text<E: Entity>(ent: &Rc<E>, name: &str) -> String {
    getp(&ent.data(None), name).as_str().unwrap_or("").to_string()
}

fn id<E: Entity>(ent: &Rc<E>) -> String {
    text(ent, "id")
}

fn ids<E: Entity>(listed: Vec<Rc<E>>) -> String {
    let mut out: Vec<String> = listed.iter().map(id).collect();
    out.sort();
    out.join(",")
}

fn texts(pairs: &[(&str, &str)]) -> Value {
    jo(pairs.iter().map(|(key, val)| (*key, Value::str(*val))).collect())
}

fn list(items: &[&str]) -> Value {
    Value::list(items.iter().map(|item| Value::str(*item)).collect())
}

fn count(val: &Value) -> usize {
    match val {
        Value::List(items) => items.borrow().len(),
        _ => 0,
    }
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
            ("v1", jo(vec![
                ("shelf_id", Value::str("a")),
                ("tags", list(&["x", "y"])),
                ("box", jo(vec![("codes", list(&["p"])), ("name", Value::str("n"))])),
            ])),
            ("v2", texts(&[("shelf_id", "b")])),
            ("v3", texts(&[])),
        ])),
        ("ticket", jo(vec![("t1", texts(&[]))])),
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
    let recent = texts(&[("engine", "google"), ("q", "coffee"), ("$action", "recent")]);
    out.push(ids(sdk.search(none()).list(recent, none()).expect("list by an action")));
    let lend = texts(&[("id", "v1"), ("reader", "ann"), ("$action", "lend")]);
    setp(&lend, "box", jo(vec![("codes", list(&[]))]));
    sdk.volume(none()).update(lend, none()).expect("lend");
    let scan = texts(&[("id", "v1"), ("page", "7"), ("$action", "scan")]);
    setp(&scan, "tags", list(&["u"]));
    sdk.volume(none()).create(scan, none()).expect("scan");
    sdk.volume(none()).remove(texts(&[("id", "v1"), ("$action", "lock")]), none()).expect("lock");
    let v1 = sdk.volume(none()).load(texts(&[("id", "v1")]), none()).expect("load v1");
    let (tags, boxed) = (getp(&v1.data(None), "tags"), getp(&v1.data(None), "box"));
    let mut kept = ["shelf_id", "reader", "page", "$action"].map(|name| text(&v1, name)).to_vec();
    kept.push(format!("{}{}", count(&tags), getp(&tags, "0").as_str().unwrap_or("")));
    kept.push(format!("{}{}", count(&getp(&boxed, "codes")), getp(&boxed, "name").as_str().unwrap_or("")));
    out.push(kept.join("/"));
    let assign = texts(&[("id", "t1"), ("reader_id", "r1"), ("$action", "assign")]);
    out.push(id(&sdk.ticket(none()).update(assign, none()).expect("assign")));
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

static const char* text_of(Entity* e, const char* name) {
  const char* text = e ? get_str(e->vt->data(e, NULL), name) : NULL;
  return text ? text : "";
}

static const char* id_of(Entity* e) {
  return text_of(e, "id");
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
  voxgig_value* box = cmap(2, "codes", clist(1, v_str("p")), "name", v_str("n"));
  voxgig_value* first = cmap(3, "shelf_id", v_str("a"), "tags", clist(2, v_str("x"), v_str("y")), "box", box);
  voxgig_value* volumes = cmap(3, "v1", first, "v2", shelf("b"), "v3", v_map());
  voxgig_value* tickets = cmap(1, "t1", v_map());
  DemoSDK* sdk = test_sdk(
    cmap(1, "entity", cmap(3, "search", searches, "volume", volumes, "ticket", tickets)), NULL);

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

  list(demo_search(sdk, NULL),
    cmap(3, "engine", v_str("google"), "q", v_str("coffee"), "$action", v_str("recent")));
  e = demo_volume(sdk, NULL);
  voxgig_value* lent = cmap(1, "codes", v_list());
  e->vt->update(e, cmap(4, "id", v_str("v1"), "reader", v_str("ann"), "box", lent, "$action", v_str("lend")),
    v_map(), &err);
  e = demo_volume(sdk, NULL);
  voxgig_value* scanned = clist(1, v_str("u"));
  e->vt->create(e, cmap(4, "id", v_str("v1"), "page", v_str("7"), "tags", scanned, "$action", v_str("scan")),
    v_map(), &err);
  e = demo_volume(sdk, NULL);
  e->vt->remove(e, cmap(2, "id", v_str("v1"), "$action", v_str("lock")), v_map(), &err);
  e = demo_volume(sdk, NULL);
  Entity* v1 = e->vt->load(e, cmap(1, "id", v_str("v1")), v_map(), &err);
  printf("%s/%s/%s/%s", text_of(v1, "shelf_id"), text_of(v1, "reader"), text_of(v1, "page"),
    text_of(v1, "$action"));
  voxgig_value* data = v1 ? v1->vt->data(v1, NULL) : v_map();
  voxgig_list* tags = voxgig_as_list(getp(data, "tags"));
  voxgig_value* kept = getp(data, "box");
  printf("/%d%s/%d%s ", (int)tags->len, voxgig_as_string(tags->items[0]),
    (int)voxgig_as_list(getp(kept, "codes"))->len, get_str(kept, "name"));
  e = demo_ticket(sdk, NULL);
  voxgig_value* assign = cmap(3, "id", v_str("t1"), "reader_id", v_str("r1"), "$action", v_str("assign"));
  printf("%s", id_of(e->vt->update(e, assign, v_map(), &err)));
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
  Value first = vmap({{"shelf_id", str("a")}, {"tags", vlist({str("x"), str("y")})},
    {"box", vmap({{"codes", vlist({str("p")})}, {"name", str("n")}})}});
  Value volumes = vmap({{"v1", first}, {"v2", shelf("b")}, {"v3", vmap()}});
  auto client = DemoSDK::testSDK(
      vmap({{"entity", vmap({
        {"search", searches}, {"volume", volumes}, {"ticket", vmap({{"t1", vmap()}})},
      })}}), Value::undef());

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

  Value recent = vmap({{"engine", str("google")}, {"q", str("coffee")}, {"$action", str("recent")}});
  out += " " + ids(client->search()->list(recent, vmap()));
  Value lent = vmap({{"codes", vlist()}});
  client->volume()->update(
    vmap({{"id", str("v1")}, {"reader", str("ann")}, {"box", lent}, {"$action", str("lend")}}), vmap());
  Value scanned = vlist({str("u")});
  client->volume()->create(
    vmap({{"id", str("v1")}, {"page", str("7")}, {"tags", scanned}, {"$action", str("scan")}}), vmap());
  client->volume()->remove(vmap({{"id", str("v1")}, {"$action", str("lock")}}), vmap());
  Value v1 = client->volume()->load(vmap({{"id", str("v1")}}), vmap())->data();
  for (const char* name : {"shelf_id", "reader", "page", "$action"}) {
    out += (std::string("shelf_id") == name ? " " : "/") + as_str(getp(v1, name));
  }
  Value tags = getp(v1, "tags"), box = getp(v1, "box");
  out += "/" + std::to_string(tags.as_list()->size()) + as_str(tags.as_list()->front());
  out += "/" + std::to_string(getp(box, "codes").as_list()->size()) + as_str(getp(box, "name"));
  Value assign = vmap({{"id", str("t1")}, {"reader_id", str("r1")}, {"$action", str("assign")}});
  out += " " + as_str(getp(client->ticket()->update(assign, vmap())->data(), "id"));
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

fn textOf(ent: anytype, name: []const u8) []const u8 {
    const val = h.getp(ent.asEntity().data(null), name);
    return if (h.is_noval(val)) "" else h.scalar_str(val);
}

fn idOf(ent: anytype) []const u8 {
    return textOf(ent, "id");
}

fn acted(id: []const u8, name: []const u8, val: []const u8, action: []const u8) Value {
    return h.jo(&.{ .{ "id", h.vstr(id) }, .{ name, h.vstr(val) }, .{ "$action", h.vstr(action) } });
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
    const first = h.jo(&.{
        .{ "shelf_id", h.vstr("a") },
        .{ "tags", h.ja(&.{ h.vstr("x"), h.vstr("y") }) },
        .{ "box", h.jo(&.{ .{ "codes", h.ja(&.{h.vstr("p")}) }, .{ "name", h.vstr("n") } }) },
    });
    const client = sdk.test_sdk(h.jo(&.{.{ "entity", h.jo(&.{
        .{ "search", h.jo(&.{
            .{ "s1", record("google", "coffee") },
            .{ "s2", record("google", "tea") },
            .{ "s3", record("bing", "coffee") },
        }) },
        .{ "volume", h.jo(&.{ .{ "v1", first }, .{ "v2", shelf("b") }, .{ "v3", h.omap() } }) },
        .{ "ticket", h.jo(&.{.{ "t1", h.omap() }}) },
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
    std.debug.print(" {s}", .{ids(client.volume(none).list(h.omap(), h.omap()))});

    const recent = h.jo(&.{
        .{ "engine", h.vstr("google") }, .{ "q", h.vstr("coffee") }, .{ "$action", h.vstr("recent") },
    });
    std.debug.print(" {s} ", .{ids(client.search(none).list(recent, h.omap()))});
    const lend = acted("v1", "reader", "ann", "lend");
    h.setp(lend, "box", h.jo(&.{.{ "codes", h.olist() }}));
    _ = client.volume(none).update(lend, h.omap());
    const scan = acted("v1", "page", "7", "scan");
    h.setp(scan, "tags", h.ja(&.{h.vstr("u")}));
    _ = client.volume(none).create(scan, h.omap());
    const lock = h.jo(&.{ .{ "id", h.vstr("v1") }, .{ "$action", h.vstr("lock") } });
    _ = client.volume(none).remove(lock, h.omap());
    switch (client.volume(none).load(h.jo(&.{.{ "id", h.vstr("v1") }}), h.omap())) {
        .ok => |v1| {
            const tags = h.getp(v1.asEntity().data(null), "tags");
            const kept = h.getp(v1.asEntity().data(null), "box");
            std.debug.print("{s}/{s}/{s}/{s}/{d}{s}/{d}{s}", .{
                textOf(v1, "shelf_id"), textOf(v1, "reader"), textOf(v1, "page"), textOf(v1, "$action"),
                tags.array.data.items.len, h.scalar_str(tags.array.data.items[0]),
                h.getp(kept, "codes").array.data.items.len, h.scalar_str(h.getp(kept, "name")),
            });
        },
        .err => |e| std.debug.print("{s}", .{e.msg}),
    }
    std.debug.print(" {s}\n", .{one(client.ticket(none).update(acted("t1", "reader_id", "r1", "assign"), h.omap()))});
}
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let record engine q = jo [("engine", Str engine); ("q", Str q)]

let shelf id = jo [("shelf_id", Str id)]

let text_of name e = match getp (e.e_data_get ()) name with Str s -> s | _ -> ""

let id_of = text_of "id"

let acted id action more = jo (("id", Str id) :: ("$action", Str action) :: more)

let ids listed = String.concat "," (List.sort compare (List.map id_of listed))

let () =
  let searches = jo [("s1", record "google" "coffee"); ("s2", record "google" "tea"); ("s3", record "bing" "coffee")] in
  let box = jo [("codes", ja [Str "p"]); ("name", Str "n")] in
  let first = jo [("shelf_id", Str "a"); ("tags", ja [Str "x"; Str "y"]); ("box", box)] in
  let volumes = jo [("v1", first); ("v2", shelf "b"); ("v3", empty_map ())] in
  let tickets = jo [("t1", empty_map ())] in
  let seeds = jo [("search", searches); ("volume", volumes); ("ticket", tickets)] in
  let client = Sdk_client.test_with (jo [("entity", seeds)]) Noval in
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
  let recent = jo [("engine", Str "google"); ("q", Str "coffee"); ("$action", Str "recent")] in
  let listed = ids ((Sdk_client.search client Noval).e_list recent (empty_map ())) in
  let lent = jo [("codes", ja [])] in
  ignore ((volume ()).e_update (acted "v1" "lend" [("reader", Str "ann"); ("box", lent)]) (empty_map ()));
  ignore ((volume ()).e_create (acted "v1" "scan" [("page", Str "7"); ("tags", ja [Str "u"])]) (empty_map ()));
  ignore ((volume ()).e_remove (acted "v1" "lock" []) (empty_map ()));
  let v1 = (volume ()).e_load (jo [("id", Str "v1")]) (empty_map ()) in
  let counted items name =
    match items with List r -> string_of_int (List.length !r) ^ name !r | _ -> "" in
  let of_text = function Str s -> s | _ -> "" in
  let held_box = getp (v1.e_data_get ()) "box" in
  let lists = [counted (getp (v1.e_data_get ()) "tags") (fun tags -> of_text (List.hd tags));
    counted (getp held_box "codes") (fun _ -> of_text (getp held_box "name"))] in
  let kept = String.concat "/"
    (List.map (fun name -> text_of name v1) ["shelf_id"; "reader"; "page"; "$action"] @ lists) in
  let assign = acted "t1" "assign" [("reader_id", Str "r1")] in
  let assigned = id_of ((Sdk_client.ticket client Noval).e_update assign (empty_map ())) in
  Printf.printf "reqd-probe: %s\n%!"
    (String.concat " " [first; second; third; loaded; updated; left; listed; kept; assigned])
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
