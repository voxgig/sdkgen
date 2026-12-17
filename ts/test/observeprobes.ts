// The test feature's update and patch, telemetry's default ids and the metrics
// sink, through a generated SDK in test mode: `observe-probe: match <case>
// <ok:id|status>`, then a `span` line per span and one `sink` line, and a
// `throwing` line for operations whose every sink and callback fails.

// The extra model: an update and a patch under a parent, and a composite id.
const OBSERVE_MODEL = `
main: kit: entity: kitten: {
  alias: field: {}
  name: "kitten"
  id: { field: "id", name: "id" }
  fields: {
    "cat_id": { h: 'CatId', n: "cat_id", r: false, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {${['update', 'patch'].map((op) => `
    ${op}: { name: "${op}", points: [ {
      g: { params: [
        { k: "param", n: "cat_id", or: "cat_id", r: true, t: "\`$STRING\`" }
        { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" }
      ] }
      m: "${'update' === op ? 'PUT' : 'PATCH'}", o: "/cat/{cat_id}/kitten/{id}"
      s: [{ lit: "cat" }, { var: "cat_id" }, { lit: "kitten" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }`).join('')}
  }
}

main: kit: flow: BasicKittenFlow: { entity: "kitten", kind: "basic", name: "BasicKittenFlow", step: [] }

main: kit: entity: rate: {
  alias: field: {}
  name: "rate"
  id: { field: "id", name: "id", parts: ["currency", "indicator"]
    from: { currency: "meta.currency", indicator: "indicator" }, sep: "/" }
  fields: {
    "currency": { h: 'Currency', n: "currency", r: true, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "indicator": { h: 'Indicator', n: "indicator", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    update: { name: "update", points: [ {
      g: { params: [
        { k: "param", n: "currency", or: "currency", r: true, t: "\`$STRING\`" }
        { k: "param", n: "indicator", or: "indicator", r: true, t: "\`$STRING\`" }
      ] }
      m: "PUT", o: "/rate/{currency}/{indicator}"
      s: [{ lit: "rate" }, { var: "currency" }, { var: "indicator" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
  }
}

main: kit: flow: BasicRateFlow: { entity: "rate", kind: "basic", name: "BasicRateFlow", step: [] }
`

// ts and js copy a seed's key into the route's last parameter.
const OBSERVE_SEED = {
  cat: { c1: { title: 'one' }, c2: { title: 'two' } },
  kitten: { k1: { cat_id: 'c1', title: 'a' } },
  rate: {
    cpi: { currency: 'USD', indicator: 'cpi' },
    gdp: { currency: 'USD', indicator: 'gdp' },
    jpy: { meta: { currency: 'JPY' }, indicator: 'jpy' },
  },
}

// [case, entity, op, data, outcome]
const OBSERVE_CASES: [string, string, string, Record<string, string>, string][] = [
  ['wrongparent', 'kitten', 'update', { id: 'k1', cat_id: 'cX', title: 'b' }, '404'],
  ['rightparent', 'kitten', 'update', { id: 'k1', cat_id: 'c1', title: 'b' }, 'ok:k1'],
  ['patchwrongparent', 'kitten', 'patch', { id: 'k1', cat_id: 'cX', title: 'b' }, '404'],
  ['patchrightparent', 'kitten', 'patch', { id: 'k1', cat_id: 'c1', title: 'b' }, 'ok:k1'],
  ['composite', 'rate', 'update', { currency: 'USD', indicator: 'gdp', title: 'x' }, 'ok:gdp'],
  ['compositemiss', 'rate', 'update', { currency: 'EUR', indicator: 'gdp', title: 'x' }, '404'],
  ['nestedpart', 'rate', 'update', { currency: 'JPY', indicator: 'jpy', title: 'y' }, 'ok:jpy'],
]

type ObserveOut = {
  match: Record<string, string>
  spans: [string, string][]
  sink: { calls: number, count: number, err: number } | null
  throwing: { calls: number, outcomes: string[] } | null
}

function observeOutcomes(out: string): ObserveOut {
  const found: ObserveOut = { match: {}, spans: [], sink: null, throwing: null }
  for (const m of out.matchAll(/observe-probe: match ([a-z]+) (\S+)/g)) {
    found.match[m[1]] = m[2]
  }
  for (const m of out.matchAll(/observe-probe: span (\S+) (\S+)/g)) {
    found.spans.push([m[1], m[2]])
  }
  const sink = /observe-probe: sink (\d+) (\d+) (\d+)/.exec(out)
  if (null != sink) {
    found.sink = { calls: Number(sink[1]), count: Number(sink[2]), err: Number(sink[3]) }
  }
  const throwing = /observe-probe: throwing (\d+) (\S+) (\S+)/.exec(out)
  if (null != throwing) {
    found.throwing = { calls: Number(throwing[1]), outcomes: [throwing[2], throwing[3]] }
  }
  return found
}

// What OpenTelemetry's W3C propagator accepts.
function w3cFailures(spans: [string, string][]): string[] {
  const bad: string[] = []
  for (const [trace, span] of spans) {
    if (!/^[0-9a-f]{32}$/.test(trace) || /^0+$/.test(trace)) bad.push('trace id ' + trace)
    if (!/^[0-9a-f]{16}$/.test(span) || /^0+$/.test(span)) bad.push('span id ' + span)
  }
  if (new Set(spans.map(([t]) => t)).size !== spans.length) bad.push('a trace id repeats')
  return bad
}

const OBSERVE_EXPECT = {
  match: {
    ...Object.fromEntries(OBSERVE_CASES.map(([name, , , , outcome]) => [name, outcome])),
    stored: 'ok:c2',
  },
  sink: { calls: 2, count: 2, err: 1 },
  throwing: { calls: 10, outcomes: ['ok:k1', 'ok:k1'] },
}


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

const seed = () => JSON.parse(${JSON.stringify(JSON.stringify(OBSERVE_SEED))})
const accessor = { kitten: 'Kitten', rate: 'Rate' }

;(async () => {
  for (const [name, entity, op, data] of ${JSON.stringify(OBSERVE_CASES)}) {
    try {
      const ent = await SDK.test({ entity: seed() })[accessor[entity]]()[op](data)
      console.log('observe-probe: match ' + name + ' ok:' + ent.data().id)
    }
    catch (e) {
      console.log('observe-probe: match ' + name + ' ' + e.status)
    }
  }

  const cat = SDK.test({ entity: seed() }).Cat()
  await cat.load({ id: 'c2' })
  console.log('observe-probe: match stored ok:' + (await cat.update({ title: 'z' })).data().id)

  const spans = []
  const sinks = []
  const client = SDK.test({ entity: seed() }, { feature: {
    telemetry: { active: true, exporter: (span) => spans.push(span) },
    metrics: { active: true, sink: (m) => sinks.push(m) },
  } })
  await client.Kitten().update({ id: 'k1', cat_id: 'c1', title: 'b' })
  try { await client.Kitten().update({ id: 'k1', cat_id: 'cX', title: 'b' }) } catch (e) { }
  for (const span of spans) console.log('observe-probe: span ' + span.traceId + ' ' + span.spanId)
  const last = sinks[sinks.length - 1]
  console.log('observe-probe: sink ' + sinks.length + ' ' + last.total.count + ' ' + last.total.err)

  let thrown = 0
  const boom = () => { thrown++; throw new Error('sink failure') }
  const failing = SDK.test({ entity: seed() }, { feature: {
    metrics: { active: true, sink: boom },
    audit: { active: true, sink: boom },
    cost: { active: true, sink: boom },
    debug: { active: true, onEntry: boom },
    telemetry: { active: true, exporter: boom },
  } })
  const outcomes = []
  for (let i = 0; i < 2; i++) {
    try {
      outcomes.push('ok:' + (await failing.Kitten().update({ id: 'k1', cat_id: 'c1', title: 'b' })).data().id)
    }
    catch (e) {
      outcomes.push('threw')
    }
  }
  console.log('observe-probe: throwing ' + thrown + ' ' + outcomes.join(' '))
})()
`


const GO_PROBE = String.raw`package sdktest

import (
	"encoding/json"
	"errors"
	"fmt"
	"testing"

	sdk "GOMODULE"
)

func observeJSON(src string) []any {
	var out []any
	if err := json.Unmarshal([]byte(src), &out); err != nil {
		panic(err)
	}
	return out
}

func observeSeed() map[string]any {
	return observeJSON(${JSON.stringify(JSON.stringify([OBSERVE_SEED]))})[0].(map[string]any)
}

func observeEntity(client *sdk.DemoSDK, name string) sdk.DemoEntity {
	if "kitten" == name {
		return client.Kitten(nil)
	}
	return client.Rate(nil)
}

func observeOutcome(res any, err error) string {
	var se *sdk.DemoError
	if errors.As(err, &se) {
		return fmt.Sprint(se.Status)
	}
	if err != nil {
		return "none"
	}
	return fmt.Sprint("ok:", res.(sdk.Entity).Data().(map[string]any)["id"])
}

func TestObserveProbe(t *testing.T) {
	for _, c := range observeJSON(${JSON.stringify(JSON.stringify(OBSERVE_CASES))}) {
		kase := c.([]any)
		ent := observeEntity(sdk.TestSDK(map[string]any{"entity": observeSeed()}, nil), kase[1].(string))
		data := kase[3].(map[string]any)
		var res any
		var err error
		if "update" == kase[2] {
			res, err = ent.Update(data, nil)
		} else {
			res, err = ent.Patch(data, nil)
		}
		fmt.Printf("observe-probe: match %s %s\n", kase[0], observeOutcome(res, err))
	}

	cat := sdk.TestSDK(map[string]any{"entity": observeSeed()}, nil).Cat(nil)
	cat.Load(map[string]any{"id": "c2"}, nil)
	fmt.Printf("observe-probe: match stored %s\n", observeOutcome(cat.Update(map[string]any{"title": "z"}, nil)))

	spans := []map[string]any{}
	sinks := []map[string]any{}
	client := sdk.TestSDK(map[string]any{"entity": observeSeed()}, map[string]any{"feature": map[string]any{
		"telemetry": map[string]any{"active": true, "exporter": func(span map[string]any) { spans = append(spans, span) }},
		"metrics":   map[string]any{"active": true, "sink": func(m map[string]any) { sinks = append(sinks, m) }},
	}})
	client.Kitten(nil).Update(map[string]any{"id": "k1", "cat_id": "c1", "title": "b"}, nil)
	client.Kitten(nil).Update(map[string]any{"id": "k1", "cat_id": "cX", "title": "b"}, nil)
	for _, span := range spans {
		fmt.Printf("observe-probe: span %v %v\n", span["traceId"], span["spanId"])
	}
	if 0 < len(sinks) {
		total := sinks[len(sinks)-1]["total"].(map[string]any)
		fmt.Printf("observe-probe: sink %d %v %v\n", len(sinks), total["count"], total["err"])
	}

	thrown := 0
	boom := func(map[string]any) { thrown++; panic("sink failure") }
	failing := sdk.TestSDK(map[string]any{"entity": observeSeed()}, map[string]any{"feature": map[string]any{
		"metrics":   map[string]any{"active": true, "sink": boom},
		"audit":     map[string]any{"active": true, "sink": boom},
		"cost":      map[string]any{"active": true, "sink": boom},
		"debug":     map[string]any{"active": true, "onEntry": boom},
		"telemetry": map[string]any{"active": true, "exporter": boom},
	}})
	o1 := observeOutcome(failing.Kitten(nil).Update(map[string]any{"id": "k1", "cat_id": "c1", "title": "b"}, nil))
	o2 := observeOutcome(failing.Kitten(nil).Update(map[string]any{"id": "k1", "cat_id": "c1", "title": "b"}, nil))
	fmt.Printf("observe-probe: throwing %d %s %s\n", thrown, o1, o2)
}
`


const PY_PROBE = String.raw`
import json

from demo_sdk import DemoSDK

SEED = ${JSON.stringify(JSON.stringify(OBSERVE_SEED))}


def outcome(fn):
    try:
        return "ok:" + str(fn().data_get()["id"])
    except Exception as e:
        return str(getattr(e, "status", "none"))


for name, entity, op, data, _ in json.loads(${JSON.stringify(JSON.stringify(OBSERVE_CASES))}):
    ent = getattr(DemoSDK.test({"entity": json.loads(SEED)}, None), entity.capitalize())(None)
    print("observe-probe: match %s %s" % (name, outcome(lambda: getattr(ent, op)(data, None))))

cat = DemoSDK.test({"entity": json.loads(SEED)}, None).Cat(None)
cat.load({"id": "c2"}, None)
print("observe-probe: match stored %s" % outcome(lambda: cat.update({"title": "z"}, None)))

spans = []
sinks = []
client = DemoSDK.test({"entity": json.loads(SEED)}, {"feature": {
    "telemetry": {"active": True, "exporter": spans.append},
    "metrics": {"active": True, "sink": sinks.append},
}})
client.Kitten(None).update({"id": "k1", "cat_id": "c1", "title": "b"}, None)
try:
    client.Kitten(None).update({"id": "k1", "cat_id": "cX", "title": "b"}, None)
except Exception:
    pass
for span in spans:
    print("observe-probe: span %s %s" % (span["traceId"], span["spanId"]))
if sinks:
    total = sinks[-1]["total"]
    print("observe-probe: sink %d %d %d" % (len(sinks), total["count"], total["err"]))

thrown = []


def boom(_m):
    thrown.append(1)
    raise RuntimeError("sink failure")


failing = DemoSDK.test({"entity": json.loads(SEED)}, {"feature": {
    "metrics": {"active": True, "sink": boom},
    "audit": {"active": True, "sink": boom},
    "cost": {"active": True, "sink": boom},
    "debug": {"active": True, "onEntry": boom},
    "telemetry": {"active": True, "exporter": boom},
}})
outcomes = [outcome(lambda: failing.Kitten(None).update({"id": "k1", "cat_id": "c1", "title": "b"}, None))
            for _ in range(2)]
print("observe-probe: throwing %d %s %s" % (len(thrown), outcomes[0], outcomes[1]))
`


const RB_PROBE = String.raw`
require 'json'
require_relative 'Demo_sdk'

SEED = ${JSON.stringify(JSON.stringify(OBSERVE_SEED))}

def outcome
  "ok:#{yield.data_get['id']}"
rescue StandardError => e
  e.respond_to?(:status) ? e.status.to_s : 'none'
end

JSON.parse(${JSON.stringify(JSON.stringify(OBSERVE_CASES))}).each do |name, entity, op, data, _|
  ent = DemoSDK.test({ 'entity' => JSON.parse(SEED) }, nil).send(entity.capitalize, nil)
  puts "observe-probe: match #{name} #{outcome { ent.send(op, data, nil) }}"
end

cat = DemoSDK.test({ 'entity' => JSON.parse(SEED) }, nil).Cat(nil)
cat.load({ 'id' => 'c2' }, nil)
puts "observe-probe: match stored #{outcome { cat.update({ 'title' => 'z' }, nil) }}"

spans = []
sinks = []
client = DemoSDK.test({ 'entity' => JSON.parse(SEED) }, { 'feature' => {
  'telemetry' => { 'active' => true, 'exporter' => ->(span) { spans << span } },
  'metrics' => { 'active' => true, 'sink' => ->(m) { sinks << m } },
} })
client.Kitten(nil).update({ 'id' => 'k1', 'cat_id' => 'c1', 'title' => 'b' }, nil)
begin
  client.Kitten(nil).update({ 'id' => 'k1', 'cat_id' => 'cX', 'title' => 'b' }, nil)
rescue StandardError
end
spans.each { |span| puts "observe-probe: span #{span['traceId']} #{span['spanId']}" }
unless sinks.empty?
  total = sinks.last['total']
  puts "observe-probe: sink #{sinks.length} #{total['count']} #{total['err']}"
end

thrown = 0
boom = ->(_m) { thrown += 1; raise 'sink failure' }
failing = DemoSDK.test({ 'entity' => JSON.parse(SEED) }, { 'feature' => {
  'metrics' => { 'active' => true, 'sink' => boom },
  'audit' => { 'active' => true, 'sink' => boom },
  'cost' => { 'active' => true, 'sink' => boom },
  'debug' => { 'active' => true, 'onEntry' => boom },
  'telemetry' => { 'active' => true, 'exporter' => boom },
} })
outcomes = 2.times.map do
  outcome { failing.Kitten(nil).update({ 'id' => 'k1', 'cat_id' => 'c1', 'title' => 'b' }, nil) }
end
puts "observe-probe: throwing #{thrown} #{outcomes.join(' ')}"
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

$seed = fn () => json_decode(${JSON.stringify(JSON.stringify(OBSERVE_SEED))}, true);

$outcome = function (callable $fn) {
    try {
        return 'ok:' . $fn()->data_get()['id'];
    } catch (\Throwable $e) {
        return isset($e->status) ? (string) $e->status : 'none';
    }
};

foreach (json_decode(${JSON.stringify(JSON.stringify(OBSERVE_CASES))}, true) as [$name, $entity, $op, $data]) {
    $ent = DemoSDK::test(['entity' => $seed()], null)->{ucfirst($entity)}(null);
    echo 'observe-probe: match ' . $name . ' ' . $outcome(fn () => $ent->$op($data, null)) . "\n";
}

$cat = DemoSDK::test(['entity' => $seed()], null)->Cat(null);
$cat->load(['id' => 'c2'], null);
echo 'observe-probe: match stored ' . $outcome(fn () => $cat->update(['title' => 'z'], null)) . "\n";

$spans = [];
$sinks = [];
$client = DemoSDK::test(['entity' => $seed()], ['feature' => [
    'telemetry' => ['active' => true, 'exporter' => function ($span) use (&$spans) { $spans[] = $span; }],
    'metrics' => ['active' => true, 'sink' => function ($m) use (&$sinks) { $sinks[] = $m; }],
]]);
// Kitten(null) is one cached entity per client; [] makes a fresh one each time.
$client->Kitten([])->update(['id' => 'k1', 'cat_id' => 'c1', 'title' => 'b'], null);
try {
    $client->Kitten([])->update(['id' => 'k1', 'cat_id' => 'cX', 'title' => 'b'], null);
} catch (\Throwable $e) {
}
foreach ($spans as $span) {
    echo 'observe-probe: span ' . $span['traceId'] . ' ' . $span['spanId'] . "\n";
}
if (!empty($sinks)) {
    $total = end($sinks)['total'];
    echo 'observe-probe: sink ' . count($sinks) . ' ' . $total['count'] . ' ' . $total['err'] . "\n";
}

$thrown = 0;
$boom = function ($m) use (&$thrown) {
    $thrown++;
    throw new \RuntimeException('sink failure');
};
$failing = DemoSDK::test(['entity' => $seed()], ['feature' => [
    'metrics' => ['active' => true, 'sink' => $boom],
    'audit' => ['active' => true, 'sink' => $boom],
    'cost' => ['active' => true, 'sink' => $boom],
    'debug' => ['active' => true, 'onEntry' => $boom],
    'telemetry' => ['active' => true, 'exporter' => $boom],
]]);
$outcomes = [];
for ($i = 0; $i < 2; $i++) {
    $outcomes[] = $outcome(fn () => $failing->Kitten([])->update(['id' => 'k1', 'cat_id' => 'c1', 'title' => 'b'], null));
}
echo 'observe-probe: throwing ' . $thrown . ' ' . implode(' ', $outcomes) . "\n";
`


const PERL_PROBE = String.raw`
use strict;
use warnings;
use lib 'lib';
use JSON::PP;
use DemoSDK;

my $seed = sub { decode_json(${JSON.stringify(JSON.stringify(OBSERVE_SEED))}) };

sub outcome {
  my ($fn) = @_;
  my $ent = eval { $fn->() };
  return 'ok:' . $ent->data_get->{id} if defined $ent;
  my $e = $@;
  return ref $e && $e->can('status') ? '' . $e->status : 'none';
}

for my $c (@{ decode_json(${JSON.stringify(JSON.stringify(OBSERVE_CASES))}) }) {
  my ($name, $entity, $op, $data) = @$c;
  my $accessor = ucfirst $entity;
  my $ent = DemoSDK->test({ entity => $seed->() }, undef)->$accessor(undef);
  print "observe-probe: match $name " . outcome(sub { $ent->$op($data, undef) }) . "\n";
}

my $cat = DemoSDK->test({ entity => $seed->() }, undef)->Cat(undef);
$cat->load({ id => 'c2' }, undef);
print 'observe-probe: match stored ' . outcome(sub { $cat->update({ title => 'z' }, undef) }) . "\n";

my (@spans, @sinks);
my $client = DemoSDK->test({ entity => $seed->() }, { feature => {
  telemetry => { active => 1, exporter => sub { push @spans, $_[0] } },
  metrics => { active => 1, sink => sub { push @sinks, $_[0] } },
} });
$client->Kitten(undef)->update({ id => 'k1', cat_id => 'c1', title => 'b' }, undef);
eval { $client->Kitten(undef)->update({ id => 'k1', cat_id => 'cX', title => 'b' }, undef) };
print "observe-probe: span $_->{traceId} $_->{spanId}\n" for @spans;
if (@sinks) {
  my $total = $sinks[-1]{total};
  print 'observe-probe: sink ' . scalar(@sinks) . " $total->{count} $total->{err}\n";
}

my $thrown = 0;
my $boom = sub { $thrown++; die "sink failure\n" };
my $failing = DemoSDK->test({ entity => $seed->() }, { feature => {
  metrics => { active => 1, sink => $boom },
  audit => { active => 1, sink => $boom },
  cost => { active => 1, sink => $boom },
  debug => { active => 1, onEntry => $boom },
  telemetry => { active => 1, exporter => $boom },
} });
my @outcomes = map {
  outcome(sub { $failing->Kitten(undef)->update({ id => 'k1', cat_id => 'c1', title => 'b' }, undef) })
} 1 .. 2;
print "observe-probe: throwing $thrown @outcomes\n";
`


// A seed or a call's data as a literal in a probe's own language.
type Lit = { str: (s: string) => string, map: (pairs: [string, string][]) => string }

function lit(v: any, f: Lit): string {
  return 'string' === typeof v ? f.str(v) :
    f.map(Object.entries(v).map(([k, x]) => [f.str(k), lit(x, f)]))
}

const JAVA_LIT: Lit = { str: (s) => JSON.stringify(s), map: (p) => 'm(' + p.flat().join(', ') + ')' }


const JAVA_PROBE = String.raw`
import java.util.*;
import java.util.function.Consumer;
import voxgig.demosdk.core.*;

public class ObserveProbe {
  static Map<String, Object> m(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < kv.length; i += 2) out.put((String) kv[i], kv[i + 1]);
    return out;
  }

  static Map<String, Object> seed() {
    return ${lit(OBSERVE_SEED, JAVA_LIT)};
  }

  static DemoSDK client(Map<String, Object> sdkopts) {
    return DemoSDK.testSDK(m("entity", seed()), sdkopts);
  }

  static SdkEntity entity(DemoSDK client, String name) {
    return "kitten".equals(name) ? client.kitten(null) : client.rate(null);
  }

  interface Op { Object run(); }

  static String outcome(Op op) {
    try {
      return "ok:" + ((Map<String, Object>) ((Entity) op.run()).data()).get("id");
    }
    catch (SdkError e) {
      return String.valueOf(e.status);
    }
  }

  @SuppressWarnings("unchecked")
  public static void main(String[] args) {
${OBSERVE_CASES.map(([name, ent, op, data]) => `    System.out.println("observe-probe: match ${name} " + outcome(() ->
      entity(client(null), "${ent}").${op}(${lit(data, JAVA_LIT)}, null)));`).join('\n')}

    SdkEntity cat = client(null).cat(null);
    cat.load(m("id", "c2"), null);
    System.out.println("observe-probe: match stored " + outcome(() -> cat.update(m("title", "z"), null)));

    List<Map<String, Object>> spans = new ArrayList<>();
    List<Map<String, Object>> sinks = new ArrayList<>();
    DemoSDK client = client(m("feature", m(
      "telemetry", m("active", true, "exporter", (Consumer<Map<String, Object>>) spans::add),
      "metrics", m("active", true, "sink", (Consumer<Map<String, Object>>) sinks::add))));
    client.kitten(null).update(m("id", "k1", "cat_id", "c1", "title", "b"), null);
    try {
      client.kitten(null).update(m("id", "k1", "cat_id", "cX", "title", "b"), null);
    }
    catch (SdkError e) {
    }
    for (Map<String, Object> span : spans) {
      System.out.println("observe-probe: span " + span.get("traceId") + " " + span.get("spanId"));
    }
    if (!sinks.isEmpty()) {
      Map<String, Object> total = (Map<String, Object>) sinks.get(sinks.size() - 1).get("total");
      System.out.println("observe-probe: sink " + sinks.size() + " " + total.get("count") + " " + total.get("err"));
    }

    int[] thrown = {0};
    Consumer<Map<String, Object>> boom = mm -> {
      thrown[0]++;
      throw new RuntimeException("sink failure");
    };
    DemoSDK failing = client(m("feature", m(
      "metrics", m("active", true, "sink", boom),
      "audit", m("active", true, "sink", boom),
      "cost", m("active", true, "sink", boom),
      "debug", m("active", true, "onEntry", boom),
      "telemetry", m("active", true, "exporter", boom))));
    String o1 = outcome(() -> failing.kitten(null).update(m("id", "k1", "cat_id", "c1", "title", "b"), null));
    String o2 = outcome(() -> failing.kitten(null).update(m("id", "k1", "cat_id", "c1", "title", "b"), null));
    System.out.println("observe-probe: throwing " + thrown[0] + " " + o1 + " " + o2);
  }
}
`


const KOTLIN_LIT: Lit = { str: (s) => JSON.stringify(s), map: (p) => 'm(' + p.flat().join(', ') + ')' }

const KOTLIN_PROBE = String.raw`package voxgig.demosdk.sdktest

import java.util.function.Consumer
import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.Entity
import voxgig.demosdk.core.SdkEntity
import voxgig.demosdk.core.SdkError

class ObserveProbe {
  private fun m(vararg kv: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (i in kv.indices step 2) out[kv[i] as String] = kv[i + 1]
    return out
  }

  private fun client(sdkopts: MutableMap<String, Any?>?): DemoSDK =
    DemoSDK.testSDK(m("entity", ${lit(OBSERVE_SEED, KOTLIN_LIT)}), sdkopts)

  private fun entity(client: DemoSDK, name: String): SdkEntity =
    if ("kitten" == name) client.kitten(null) else client.rate(null)

  private fun outcome(op: () -> Any?): String =
    try {
      "ok:" + ((op() as Entity).data() as Map<*, *>)["id"]
    } catch (e: SdkError) {
      e.status.toString()
    }

  @Test
  fun observeProbe() {
${OBSERVE_CASES.map(([name, ent, op, data]) => `    println("observe-probe: match ${name} " + outcome { entity(client(null), "${ent}").${op}(${lit(data, KOTLIN_LIT)}, null) })`).join('\n')}

    val cat = client(null).cat(null)
    cat.load(m("id", "c2"), null)
    println("observe-probe: match stored " + outcome { cat.update(m("title", "z"), null) })

    val spans = mutableListOf<MutableMap<String, Any?>>()
    val sinks = mutableListOf<MutableMap<String, Any?>>()
    val client = client(m("feature", m(
      "telemetry", m("active", true, "exporter", Consumer<MutableMap<String, Any?>> { spans.add(it) }),
      "metrics", m("active", true, "sink", Consumer<MutableMap<String, Any?>> { sinks.add(it) }))))
    client.kitten(null).update(m("id", "k1", "cat_id", "c1", "title", "b"), null)
    try {
      client.kitten(null).update(m("id", "k1", "cat_id", "cX", "title", "b"), null)
    } catch (e: SdkError) {
    }
    for (span in spans) println("observe-probe: span " + span["traceId"] + " " + span["spanId"])
    if (sinks.isNotEmpty()) {
      val total = sinks.last()["total"] as Map<*, *>
      println("observe-probe: sink " + sinks.size + " " + total["count"] + " " + total["err"])
    }

    var thrown = 0
    val boom = Consumer<MutableMap<String, Any?>> {
      thrown++
      throw RuntimeException("sink failure")
    }
    val boomAny = Consumer<Any?> {
      thrown++
      throw RuntimeException("sink failure")
    }
    val failing = client(m("feature", m(
      "metrics", m("active", true, "sink", boom),
      "audit", m("active", true, "sink", boom),
      "cost", m("active", true, "sink", boomAny),
      "debug", m("active", true, "onEntry", boom),
      "telemetry", m("active", true, "exporter", boom))))
    val o1 = outcome { failing.kitten(null).update(m("id", "k1", "cat_id", "c1", "title", "b"), null) }
    val o2 = outcome { failing.kitten(null).update(m("id", "k1", "cat_id", "c1", "title", "b"), null) }
    println("observe-probe: throwing " + thrown + " " + o1 + " " + o2)
  }
}
`


const SCALA_PROBE = String.raw`
import java.util.{ArrayList, LinkedHashMap, Map => JMap}
import java.util.function.Consumer
import voxgig.demosdk.core.{DemoSDK, Entity, SdkEntity, SdkError}

object ObserveProbeMain {
  private def m(kv: Object*): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    kv.grouped(2).foreach(p => out.put(p(0).asInstanceOf[String], p(1)))
    out
  }

  private def client(sdkopts: JMap[String, Object]): DemoSDK =
    DemoSDK.testSDK(m("entity", ${lit(OBSERVE_SEED, KOTLIN_LIT)}), sdkopts)

  private def entity(client: DemoSDK, name: String): SdkEntity =
    if ("kitten" == name) client.kitten(null) else client.rate(null)

  private def outcome(op: => Object): String =
    try "ok:" + op.asInstanceOf[Entity].data().asInstanceOf[JMap[String, Object]].get("id")
    catch { case e: SdkError => String.valueOf(e.status) }

  def main(args: Array[String]): Unit = {
${OBSERVE_CASES.map(([name, ent, op, data]) => `    println("observe-probe: match ${name} " + outcome(entity(client(null), "${ent}").${op}(${lit(data, KOTLIN_LIT)}, null)))`).join('\n')}

    val cat = client(null).cat(null)
    cat.load(m("id", "c2"), null)
    println("observe-probe: match stored " + outcome(cat.update(m("title", "z"), null)))

    val spans = new ArrayList[JMap[String, Object]]()
    val sinks = new ArrayList[JMap[String, Object]]()
    val c = client(m("feature", m(
      "telemetry", m("active", java.lang.Boolean.TRUE, "exporter", (s => spans.add(s)): Consumer[JMap[String, Object]]),
      "metrics", m("active", java.lang.Boolean.TRUE, "sink", (s => sinks.add(s)): Consumer[JMap[String, Object]]))))
    c.kitten(null).update(m("id", "k1", "cat_id", "c1", "title", "b"), null)
    try c.kitten(null).update(m("id", "k1", "cat_id", "cX", "title", "b"), null)
    catch { case _: SdkError => }
    spans.forEach(span => println("observe-probe: span " + span.get("traceId") + " " + span.get("spanId")))
    if (!sinks.isEmpty) {
      val total = sinks.get(sinks.size - 1).get("total").asInstanceOf[JMap[String, Object]]
      println("observe-probe: sink " + sinks.size + " " + total.get("count") + " " + total.get("err"))
    }

    var thrown = 0
    val boom: Consumer[JMap[String, Object]] = _ => {
      thrown += 1
      throw new RuntimeException("sink failure")
    }
    val boomAny: Consumer[Object] = _ => {
      thrown += 1
      throw new RuntimeException("sink failure")
    }
    val failing = client(m("feature", m(
      "metrics", m("active", java.lang.Boolean.TRUE, "sink", boom),
      "audit", m("active", java.lang.Boolean.TRUE, "sink", boom),
      "cost", m("active", java.lang.Boolean.TRUE, "sink", boomAny),
      "debug", m("active", java.lang.Boolean.TRUE, "onEntry", boom),
      "telemetry", m("active", java.lang.Boolean.TRUE, "exporter", boom))))
    val o1 = outcome(failing.kitten(null).update(m("id", "k1", "cat_id", "c1", "title", "b"), null))
    val o2 = outcome(failing.kitten(null).update(m("id", "k1", "cat_id", "c1", "title", "b"), null))
    println("observe-probe: throwing " + thrown + " " + o1 + " " + o2)
  }
}
`


const CSHARP_LIT: Lit = { str: (s) => JSON.stringify(s), map: (p) => 'M(' + p.flat().join(', ') + ')' }

const CSHARP_PROBE = String.raw`
using DemoSdk;

public static class ObserveProbe
{
    static Dictionary<string, object?> M(params object?[] kv)
    {
        var outm = new Dictionary<string, object?>();
        for (var i = 0; i < kv.Length; i += 2) outm[(string)kv[i]!] = kv[i + 1];
        return outm;
    }

    static DemoSDK Client(Dictionary<string, object?>? sdkopts) =>
        DemoSDK.TestSDK(M("entity", ${lit(OBSERVE_SEED, CSHARP_LIT)}), sdkopts);

    static DemoEntityBase Entity(DemoSDK client, string name) =>
        "kitten" == name ? client.Kitten() : client.Rate();

    static string Outcome(Func<object?> op)
    {
        try
        {
            var data = (Dictionary<string, object?>)((IEntity)op()!).Data()!;
            return "ok:" + data["id"];
        }
        catch (DemoError e)
        {
            return e.Status.ToString();
        }
    }

    public static void Main()
    {
${OBSERVE_CASES.map(([name, ent, op, data]) => `        Console.WriteLine("observe-probe: match ${name} " + Outcome(() => Entity(Client(null), "${ent}").${op[0].toUpperCase() + op.slice(1)}(${lit(data, CSHARP_LIT)}, null)));`).join('\n')}

        var cat = Client(null).Cat();
        cat.Load(M("id", "c2"), null);
        Console.WriteLine("observe-probe: match stored " + Outcome(() => cat.Update(M("title", "z"), null)));

        var spans = new List<Dictionary<string, object?>>();
        var sinks = new List<Dictionary<string, object?>>();
        var client = Client(M("feature", M(
            "telemetry", M("active", true, "exporter", (Action<Dictionary<string, object?>>)spans.Add),
            "metrics", M("active", true, "sink", (Action<Dictionary<string, object?>>)sinks.Add))));
        client.Kitten().Update(M("id", "k1", "cat_id", "c1", "title", "b"), null);
        try
        {
            client.Kitten().Update(M("id", "k1", "cat_id", "cX", "title", "b"), null);
        }
        catch (DemoError)
        {
        }
        foreach (var span in spans)
        {
            Console.WriteLine("observe-probe: span " + span["traceId"] + " " + span["spanId"]);
        }
        if (0 < sinks.Count)
        {
            var total = (Dictionary<string, object?>)sinks[^1]["total"]!;
            Console.WriteLine("observe-probe: sink " + sinks.Count + " " + total["count"] + " " + total["err"]);
        }

        var thrown = 0;
        Action<Dictionary<string, object?>> boom = _ =>
        {
            thrown++;
            throw new InvalidOperationException("sink failure");
        };
        Action<DemoSdk.Feature.CostRecord> boomCost = _ =>
        {
            thrown++;
            throw new InvalidOperationException("sink failure");
        };
        var failing = Client(M("feature", M(
            "metrics", M("active", true, "sink", boom),
            "audit", M("active", true, "sink", boom),
            "cost", M("active", true, "sink", boomCost),
            "debug", M("active", true, "onEntry", boom),
            "telemetry", M("active", true, "exporter", boom))));
        var o1 = Outcome(() => failing.Kitten().Update(M("id", "k1", "cat_id", "c1", "title", "b"), null));
        var o2 = Outcome(() => failing.Kitten().Update(M("id", "k1", "cat_id", "c1", "title", "b"), null));
        Console.WriteLine("observe-probe: throwing " + thrown + " " + o1 + " " + o2);
    }
}
`


const SWIFT_LIT: Lit = {
  str: (s) => JSON.stringify(s),
  map: (p) => '.map(vm(' + p.map(([k, v]) => '(' + k + ', ' + (v.startsWith('.map') ? v : '.string(' + v + ')') + ')').join(', ') + '))',
}

const SWIFT_PROBE = String.raw`import Foundation
import XCTest
@testable import DemoSdk

struct ObserveSinkFailure: Error {}

final class ObserveProbeTest: XCTestCase {
  func client(_ sdkopts: VMap?) -> DemoSDK {
    return try! DemoSDK.testSDK(vm(("entity", ${lit(OBSERVE_SEED, SWIFT_LIT)})), sdkopts)
  }

  // An operation's entity is the one it was called on, whose data the op updates.
  func outcome(_ ent: DemoEntityBase, _ op: (DemoEntityBase) throws -> Value) -> String {
    do {
      _ = try op(ent)
      return "ok:" + (gp(ent.data(nil), "id").asString ?? "")
    } catch let e as DemoError {
      return String(e.status)
    } catch {
      return "none"
    }
  }

  func testObserveProbe() throws {
${OBSERVE_CASES.map(([name, ent, op, data]) => `    print("observe-probe: match ${name} " + outcome(client(nil).${ent[0].toUpperCase() + ent.slice(1)}()) { try $0.${op}(${lit(data, SWIFT_LIT).replace(/^\.map\(/, '').replace(/\)$/, '')}, nil) })`).join('\n')}

    let cat = client(nil).Cat()
    _ = try cat.load(vm(("id", .string("c2"))), nil)
    print("observe-probe: match stored " + outcome(cat) { try $0.update(vm(("title", .string("z"))), nil) })

    var spans: [VMap] = []
    var sinks: [VMap] = []
    let exporter: (VMap) -> Void = { spans.append($0) }
    let sink: (VMap) -> Void = { sinks.append($0) }
    let c = client(vm(("feature", .map(vm(
      ("telemetry", .map(vm(("active", .bool(true)), ("exporter", .nat(exporter))))),
      ("metrics", .map(vm(("active", .bool(true)), ("sink", .nat(sink))))))))))
    _ = try c.Kitten().update(vm(("id", .string("k1")), ("cat_id", .string("c1")), ("title", .string("b"))), nil)
    _ = try? c.Kitten().update(vm(("id", .string("k1")), ("cat_id", .string("cX")), ("title", .string("b"))), nil)
    for span in spans {
      print("observe-probe: span " + (gp(span, "traceId").asString ?? "") + " " + (gp(span, "spanId").asString ?? ""))
    }
    if let last = sinks.last {
      let total = gp(last, "total")
      print("observe-probe: sink \(sinks.count) " + stringify(gp(total, "count")) + " " + stringify(gp(total, "err")))
    }

    var thrown = 0
    let boom: (VMap) throws -> Void = { _ in
      thrown += 1
      throw ObserveSinkFailure()
    }
    let count: (VMap) -> Void = { _ in thrown += 1 }
    let countCost: (CostRecord) -> Void = { _ in thrown += 1 }
    let failing = client(vm(("feature", .map(vm(
      ("metrics", .map(vm(("active", .bool(true)), ("sink", .nat(boom))))),
      ("audit", .map(vm(("active", .bool(true)), ("sink", .nat(boom))))),
      ("cost", .map(vm(("active", .bool(true)), ("sink", .nat(countCost))))),
      ("debug", .map(vm(("active", .bool(true)), ("onEntry", .nat(count))))),
      ("telemetry", .map(vm(("active", .bool(true)), ("exporter", .nat(count))))))))))
    let o1 = outcome(failing.Kitten()) { try $0.update(vm(("id", .string("k1")), ("cat_id", .string("c1")), ("title", .string("b"))), nil) }
    let o2 = outcome(failing.Kitten()) { try $0.update(vm(("id", .string("k1")), ("cat_id", .string("c1")), ("title", .string("b"))), nil) }
    print("observe-probe: throwing \(thrown) \(o1) \(o2)")
  }
}
`


const RUST_PROBE = String.raw`
use std::cell::RefCell;
use std::rc::Rc;

use demo_sdk::{getp, jo, json_parse, test_sdk, vfn, DemoEntityBase, DemoError, DemoSDK, Entity, Value};

fn seed() -> Value {
    json_parse(${JSON.stringify(JSON.stringify(OBSERVE_SEED))}).unwrap()
}

fn client(sdkopts: Value) -> Rc<DemoSDK> {
    test_sdk(jo(vec![("entity", seed())]), sdkopts)
}

fn outcome<E: Entity>(res: Result<Rc<E>, DemoError>) -> String {
    match res {
        Ok(ent) => match getp(&ent.data(None), "id") {
            Value::Str(s) => format!("ok:{}", s),
            _ => "ok:".to_string(),
        },
        Err(e) => e.status.to_string(),
    }
}

fn call<E: DemoEntityBase>(ent: Rc<E>, op: &str, data: Value) -> String {
    outcome(if "update" == op { ent.update(data, Value::Noval) } else { ent.patch(data, Value::Noval) })
}

fn text(v: &Value) -> String {
    match v {
        Value::Str(s) => s.to_string(),
        Value::Num(n) => format!("{}", n),
        _ => String::new(),
    }
}

#[test]
fn observe_probe() {
    let cases = json_parse(${JSON.stringify(JSON.stringify(OBSERVE_CASES))}).unwrap();
    if let Value::List(l) = &cases {
        for c in l.borrow().iter() {
            let get = |i: f64| demo_sdk::utility::voxgigstruct::get_elem(c, &Value::Num(i), Value::Noval);
            let (name, entity, op, data) = (text(&get(0.0)), text(&get(1.0)), text(&get(2.0)), get(3.0));
            let out = if "kitten" == entity {
                call(client(Value::Noval).kitten(Value::Noval), &op, data)
            } else {
                call(client(Value::Noval).rate(Value::Noval), &op, data)
            };
            println!("observe-probe: match {} {}", name, out);
        }
    }

    let cat = client(Value::Noval).cat(Value::Noval);
    let _ = cat.load(jo(vec![("id", Value::str("c2"))]), Value::Noval);
    println!("observe-probe: match stored {}", outcome(cat.update(jo(vec![("title", Value::str("z"))]), Value::Noval)));

    let spans: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let sinks: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let (sp, sk) = (spans.clone(), sinks.clone());
    let c = client(jo(vec![("feature", jo(vec![
        ("telemetry", jo(vec![("active", Value::Bool(true)),
            ("exporter", vfn(move |s| { sp.borrow_mut().push(s.clone()); Value::Noval }))])),
        ("metrics", jo(vec![("active", Value::Bool(true)),
            ("sink", vfn(move |m| { sk.borrow_mut().push(m.clone()); Value::Noval }))])),
    ]))]));
    let _ = c.kitten(Value::Noval).update(
        jo(vec![("id", Value::str("k1")), ("cat_id", Value::str("c1")), ("title", Value::str("b"))]), Value::Noval);
    let _ = c.kitten(Value::Noval).update(
        jo(vec![("id", Value::str("k1")), ("cat_id", Value::str("cX")), ("title", Value::str("b"))]), Value::Noval);
    for span in spans.borrow().iter() {
        println!("observe-probe: span {} {}", text(&getp(span, "traceId")), text(&getp(span, "spanId")));
    }
    let calls = sinks.borrow().len();
    let last = sinks.borrow().last().cloned();
    if let Some(last) = last {
        let total = getp(&last, "total");
        println!("observe-probe: sink {} {} {}", calls,
            text(&getp(&total, "count")), text(&getp(&total, "err")));
    }

    let thrown: Rc<std::cell::Cell<i64>> = Rc::new(std::cell::Cell::new(0));
    let th = thrown.clone();
    let boom = vfn(move |_m| {
        th.set(th.get() + 1);
        panic!("sink failure")
    });
    let failing = client(jo(vec![("feature", jo(vec![
        ("metrics", jo(vec![("active", Value::Bool(true)), ("sink", boom.clone())])),
        ("audit", jo(vec![("active", Value::Bool(true)), ("sink", boom.clone())])),
        ("cost", jo(vec![("active", Value::Bool(true)), ("sink", boom.clone())])),
        ("debug", jo(vec![("active", Value::Bool(true)), ("onEntry", boom.clone())])),
        ("telemetry", jo(vec![("active", Value::Bool(true)), ("exporter", boom)])),
    ]))]));
    let kitten = || jo(vec![("id", Value::str("k1")), ("cat_id", Value::str("c1")), ("title", Value::str("b"))]);
    let o1 = outcome(failing.kitten(Value::Noval).update(kitten(), Value::Noval));
    let o2 = outcome(failing.kitten(Value::Noval).update(kitten(), Value::Noval));
    println!("observe-probe: throwing {} {} {}", thrown.get(), o1, o2);
}
`


const C_PROBE = String.raw`
#include "sdk.h"
#include "api.h"
#include <stdio.h>
#include <string.h>

static voxgig_value* seed(void) {
  return json_parse(${JSON.stringify(JSON.stringify(OBSERVE_SEED))});
}

static DemoSDK* client(voxgig_value* sdkopts) {
  return test_sdk(cmap(1, "entity", seed()), sdkopts);
}

static void outcome(char* out, size_t n, Entity* res, PNError* err) {
  if (err) snprintf(out, n, "%d", err->status);
  else {
    voxgig_value* id = getp(res->vt->data(res, NULL), "id");
    snprintf(out, n, "ok:%s", voxgig_is_string(id) ? voxgig_as_string(id) : "");
  }
}

static voxgig_value* spans;
static voxgig_value* sinks;

static voxgig_value* keep(void* ud, voxgig_value* arg) {
  voxgig_list_push(voxgig_as_list((voxgig_value*)ud), voxgig_retain(arg));
  return v_undef();
}

// C has no exceptions: a failing sink counts the call and returns no value.
static voxgig_value* boom(void* ud, voxgig_value* arg) {
  (void)arg;
  (*(int*)ud)++;
  return NULL;
}

static const char* text(voxgig_value* v) {
  static char buf[64];
  if (voxgig_is_string(v)) return voxgig_as_string(v);
  snprintf(buf, sizeof(buf), "%.0f", voxgig_is_number(v) ? voxgig_as_double(v) : -1.0);
  return buf;
}

int main(void) {
  voxgig_value* cases = json_parse(${JSON.stringify(JSON.stringify(OBSERVE_CASES))});
  voxgig_list* cl = voxgig_as_list(cases);
  char out[64];
  for (size_t i = 0; i < cl->len; i++) {
    voxgig_list* c = voxgig_as_list(cl->items[i]);
    const char* name = voxgig_as_string(c->items[0]);
    const char* entity = voxgig_as_string(c->items[1]);
    const char* op = voxgig_as_string(c->items[2]);
    Entity* e = 0 == strcmp(entity, "kitten") ? demo_kitten(client(NULL), NULL) : demo_rate(client(NULL), NULL);
    PNError* err = NULL;
    Entity* res = 0 == strcmp(op, "update") ? e->vt->update(e, c->items[3], v_map(), &err)
                                            : e->vt->patch(e, c->items[3], v_map(), &err);
    outcome(out, sizeof(out), res, err);
    printf("observe-probe: match %s %s\n", name, out);
  }

  Entity* cat = demo_cat(client(NULL), NULL);
  PNError* err = NULL;
  cat->vt->load(cat, cmap(1, "id", v_str("c2")), v_map(), &err);
  err = NULL;
  Entity* res = cat->vt->update(cat, cmap(1, "title", v_str("z")), v_map(), &err);
  outcome(out, sizeof(out), res, err);
  printf("observe-probe: match stored %s\n", out);

  spans = v_list();
  sinks = v_list();
  DemoSDK* sdk = client(cmap(1, "feature", cmap(2,
    "telemetry", cmap(2, "active", v_bool(true), "exporter", vfn(keep, spans)),
    "metrics", cmap(2, "active", v_bool(true), "sink", vfn(keep, sinks)))));
  Entity* k1 = demo_kitten(sdk, NULL);
  err = NULL;
  k1->vt->update(k1, cmap(3, "id", v_str("k1"), "cat_id", v_str("c1"), "title", v_str("b")), v_map(), &err);
  Entity* k2 = demo_kitten(sdk, NULL);
  err = NULL;
  k2->vt->update(k2, cmap(3, "id", v_str("k1"), "cat_id", v_str("cX"), "title", v_str("b")), v_map(), &err);
  voxgig_list* sl = voxgig_as_list(spans);
  for (size_t i = 0; i < sl->len; i++) {
    printf("observe-probe: span %s", text(getp(sl->items[i], "traceId")));
    printf(" %s\n", text(getp(sl->items[i], "spanId")));
  }
  voxgig_list* kl = voxgig_as_list(sinks);
  if (0 < kl->len) {
    voxgig_value* total = getp(kl->items[kl->len - 1], "total");
    printf("observe-probe: sink %zu %s", kl->len, text(getp(total, "count")));
    printf(" %s\n", text(getp(total, "err")));
  }

  static int thrown = 0;
  DemoSDK* failing = client(cmap(1, "feature", cmap(5,
    "metrics", cmap(2, "active", v_bool(true), "sink", vfn(boom, &thrown)),
    "audit", cmap(2, "active", v_bool(true), "sink", vfn(boom, &thrown)),
    "cost", cmap(2, "active", v_bool(true), "sink", vfn(boom, &thrown)),
    "debug", cmap(2, "active", v_bool(true), "onEntry", vfn(boom, &thrown)),
    "telemetry", cmap(2, "active", v_bool(true), "exporter", vfn(boom, &thrown)))));
  char o1[64];
  char o2[64];
  Entity* f1 = demo_kitten(failing, NULL);
  err = NULL;
  res = f1->vt->update(f1, cmap(3, "id", v_str("k1"), "cat_id", v_str("c1"), "title", v_str("b")), v_map(), &err);
  outcome(o1, sizeof(o1), res, err);
  Entity* f2 = demo_kitten(failing, NULL);
  err = NULL;
  res = f2->vt->update(f2, cmap(3, "id", v_str("k1"), "cat_id", v_str("c1"), "title", v_str("b")), v_map(), &err);
  outcome(o2, sizeof(o2), res, err);
  printf("observe-probe: throwing %d %s %s\n", thrown, o1, o2);
  return 0;
}
`


const CPP_PROBE = String.raw`
#include <functional>
#include <iostream>
#include <stdexcept>
#include <string>

#include "harness.hpp"

using namespace sdk;

static Value seed() {
  return vs::parse_json(${JSON.stringify(JSON.stringify(OBSERVE_SEED))});
}

static std::shared_ptr<DemoSDK> client(Value sdkopts) {
  return DemoSDK::testSDK(vmap({{"entity", seed()}}), sdkopts);
}

static std::string outcome(std::function<SdkEntityPtr()> op) {
  try {
    Value id = getp(op()->data(), "id");
    return "ok:" + (id.is_string() ? id.as_string() : std::string(""));
  }
  catch (const SdkErrorPtr& e) {
    return std::to_string(e->status);
  }
}

static Value collect(Value into) {
  vs::Injector fn = [into](vs::Injection&, const Value& args, const std::string&, const Value&) {
    into.as_list()->push_back(vs::getelem(args, Value(int64_t(0))));
    return Value::undef();
  };
  return Value(fn);
}

static std::string text(const Value& v) {
  return v.is_string() ? v.as_string() : vs::stringify(v);
}

int main() {
  Value cases = vs::parse_json(${JSON.stringify(JSON.stringify(OBSERVE_CASES))});
  for (const auto& c : *cases.as_list()) {
    std::string name = text(vs::getelem(c, Value(int64_t(0))));
    std::string entity = text(vs::getelem(c, Value(int64_t(1))));
    std::string op = text(vs::getelem(c, Value(int64_t(2))));
    Value data = vs::getelem(c, Value(int64_t(3)));
    // An entity holds its client by a plain pointer, so the client must outlive it.
    auto sdk = client(Value::undef());
    std::cout << "observe-probe: match " << name << " " << outcome([&]() -> SdkEntityPtr {
      std::shared_ptr<SdkEntity> e;
      if ("kitten" == entity) e = sdk->kitten();
      else e = sdk->rate();
      return "update" == op ? e->update(data, vmap()) : e->patch(data, vmap());
    }) << std::endl;
  }

  auto catsdk = client(Value::undef());
  auto cat = catsdk->cat();
  cat->load(vmap({{"id", Value("c2")}}), vmap());
  std::cout << "observe-probe: match stored "
            << outcome([&]() { return cat->update(vmap({{"title", Value("z")}}), vmap()); }) << std::endl;

  Value spans = vlist();
  Value sinks = vlist();
  auto sdk = client(vmap({{"feature", vmap({
    {"telemetry", vmap({{"active", Value(true)}, {"exporter", collect(spans)}})},
    {"metrics", vmap({{"active", Value(true)}, {"sink", collect(sinks)}})},
  })}}));
  sdk->kitten()->update(vmap({{"id", Value("k1")}, {"cat_id", Value("c1")}, {"title", Value("b")}}), vmap());
  try {
    sdk->kitten()->update(vmap({{"id", Value("k1")}, {"cat_id", Value("cX")}, {"title", Value("b")}}), vmap());
  }
  catch (const SdkErrorPtr&) {
  }
  for (const auto& span : *spans.as_list()) {
    std::cout << "observe-probe: span " << text(getp(span, "traceId")) << " " << text(getp(span, "spanId")) << std::endl;
  }
  if (!sinks.as_list()->empty()) {
    Value total = getp(sinks.as_list()->back(), "total");
    std::cout << "observe-probe: sink " << sinks.as_list()->size() << " " << text(getp(total, "count"))
              << " " << text(getp(total, "err")) << std::endl;
  }

  int thrown = 0;
  vs::Injector boomfn = [&thrown](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
    thrown++;
    throw std::runtime_error("sink failure");
  };
  Value boom(boomfn);
  auto failing = client(vmap({{"feature", vmap({
    {"metrics", vmap({{"active", Value(true)}, {"sink", boom}})},
    {"audit", vmap({{"active", Value(true)}, {"sink", boom}})},
    {"cost", vmap({{"active", Value(true)}, {"sink", boom}})},
    {"debug", vmap({{"active", Value(true)}, {"onEntry", boom}})},
    {"telemetry", vmap({{"active", Value(true)}, {"exporter", boom}})},
  })}}));
  auto kitten = []() { return vmap({{"id", Value("k1")}, {"cat_id", Value("c1")}, {"title", Value("b")}}); };
  std::string o1 = outcome([&]() { return failing->kitten()->update(kitten(), vmap()); });
  std::string o2 = outcome([&]() { return failing->kitten()->update(kitten(), vmap()); });
  std::cout << "observe-probe: throwing " << thrown << " " << o1 << " " << o2 << std::endl;
  return 0;
}
`


const CLOJURE_PROBE = String.raw`
(require '[sdk.api :as api]
         '[sdk.core :as core]
         '[voxgig.struct :as vs]
         '[sdk.entity.cat :as e-cat]
         '[sdk.entity.kitten :as e-kitten]
         '[sdk.entity.rate :as e-rate])

(defn seed [] (core/json-parse ${JSON.stringify(JSON.stringify(OBSERVE_SEED))}))

(defn client [sdkopts] (api/test-sdk (vs/jm "entity" (seed)) sdkopts))

(defn outcome [f]
  (try
    (str "ok:" (vs/getprop ((:data-get (f))) "id"))
    (catch clojure.lang.ExceptionInfo t
      (str (core/err-status (core/ex->sdk t))))))

(doseq [c (vec (core/json-parse ${JSON.stringify(JSON.stringify(OBSERVE_CASES))}))]
  (let [[name entity op data] (vec c)
        sdk (client nil)
        [ent opfn] (if (= "kitten" entity)
                     [(api/kitten sdk nil) (if (= "update" op) e-kitten/update e-kitten/patch)]
                     [(api/rate sdk nil) e-rate/update])]
    (println (str "observe-probe: match " name " " (outcome #(opfn ent data nil))))))

(let [cat (api/cat (client nil) nil)]
  (e-cat/load cat (vs/jm "id" "c2") nil)
  (println (str "observe-probe: match stored " (outcome #(e-cat/update cat (vs/jm "title" "z") nil)))))

(let [spans (atom [])
      sinks (atom [])
      sdk (client (vs/jm "feature" (vs/jm
                    "telemetry" (vs/jm "active" true "exporter" (fn [s] (swap! spans conj s)))
                    "metrics" (vs/jm "active" true "sink" (fn [m] (swap! sinks conj m))))))]
  (e-kitten/update (api/kitten sdk nil) (vs/jm "id" "k1" "cat_id" "c1" "title" "b") nil)
  (try (e-kitten/update (api/kitten sdk nil) (vs/jm "id" "k1" "cat_id" "cX" "title" "b") nil)
       (catch clojure.lang.ExceptionInfo _ nil))
  (doseq [span @spans]
    (println (str "observe-probe: span " (vs/getprop span "traceId") " " (vs/getprop span "spanId"))))
  (when (seq @sinks)
    (let [total (vs/getprop (last @sinks) "total")]
      (println (str "observe-probe: sink " (count @sinks) " " (vs/getprop total "count") " " (vs/getprop total "err"))))))

(let [thrown (atom 0)
      boom (fn [_] (swap! thrown inc) (throw (RuntimeException. "sink failure")))
      sdk (client (vs/jm "feature" (vs/jm
                    "metrics" (vs/jm "active" true "sink" boom)
                    "audit" (vs/jm "active" true "sink" boom)
                    "cost" (vs/jm "active" true "sink" boom)
                    "debug" (vs/jm "active" true "onEntry" boom)
                    "telemetry" (vs/jm "active" true "exporter" boom))))
      run #(outcome (fn [] (e-kitten/update (api/kitten sdk nil) (vs/jm "id" "k1" "cat_id" "c1" "title" "b") nil)))
      o1 (run)
      o2 (run)]
  (println (str "observe-probe: throwing " @thrown " " o1 " " o2)))
`


const LUA_PROBE = String.raw`
local json = require("dkjson")
local sdk = require("demo_sdk")

local function seed() return json.decode(${JSON.stringify(JSON.stringify(OBSERVE_SEED))}) end

local function client(sdkopts) return sdk.test({ entity = seed() }, sdkopts) end

local function outcome(ent, err)
  if err ~= nil then return tostring(err.status) end
  return "ok:" .. tostring(ent:data_get()["id"])
end

for _, c in ipairs(json.decode(${JSON.stringify(JSON.stringify(OBSERVE_CASES))})) do
  local name, entity, op, data = c[1], c[2], c[3], c[4]
  local cl = client(nil)
  local ent = entity == "kitten" and cl:Kitten(nil) or cl:Rate(nil)
  print("observe-probe: match " .. name .. " " .. outcome(ent[op](ent, data, nil)))
end

local cat = client(nil):Cat(nil)
cat:load({ id = "c2" }, nil)
print("observe-probe: match stored " .. outcome(cat:update({ title = "z" }, nil)))

local spans, sinks = {}, {}
local cl = client({ feature = {
  telemetry = { active = true, exporter = function(span) table.insert(spans, span) end },
  metrics = { active = true, sink = function(m) table.insert(sinks, m) end },
} })
-- Kitten(nil) is one cached entity per client; {} makes a fresh one each time.
cl:Kitten({}):update({ id = "k1", cat_id = "c1", title = "b" }, nil)
cl:Kitten({}):update({ id = "k1", cat_id = "cX", title = "b" }, nil)
for _, span in ipairs(spans) do
  print("observe-probe: span " .. span.traceId .. " " .. span.spanId)
end
if #sinks > 0 then
  local total = sinks[#sinks].total
  print("observe-probe: sink " .. #sinks .. " " .. string.format("%d %d", total.count, total.err))
end

local thrown = 0
local function boom() thrown = thrown + 1; error("sink failure") end
local failing = client({ feature = {
  metrics = { active = true, sink = boom },
  audit = { active = true, sink = boom },
  cost = { active = true, sink = boom },
  debug = { active = true, onEntry = boom },
  telemetry = { active = true, exporter = boom },
} })
local o1 = outcome(failing:Kitten({}):update({ id = "k1", cat_id = "c1", title = "b" }, nil))
local o2 = outcome(failing:Kitten({}):update({ id = "k1", cat_id = "c1", title = "b" }, nil))
print("observe-probe: throwing " .. thrown .. " " .. o1 .. " " .. o2)
`


const ELIXIR_PROBE = String.raw`
defmodule Demo.ObserveProbeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  defp seed, do: Demo.Json.parse(${JSON.stringify(JSON.stringify(OBSERVE_SEED))})

  defp client(sdkopts), do: Demo.test(S.jm(["entity", seed()]), sdkopts)

  defp outcome(f) do
    try do
      ent = f.()
      "ok:" <> to_string(S.getprop(Demo.EntityBase.data_get(ent), "id"))
    rescue
      e in Demo.Error -> to_string(Demo.Error.status(e))
    end
  end

  test "observe probe" do
    cases = Demo.Json.parse(${JSON.stringify(JSON.stringify(OBSERVE_CASES))})

    for i <- 0..(S.size(cases) - 1) do
      c = S.getelem(cases, i)
      [name, entity, op, data] = Enum.map(0..3, &S.getelem(c, &1))
      sdk = client(nil)
      {mod, ent} = if entity == "kitten", do: {Demo.Entity.Kitten, Demo.kitten(sdk)}, else: {Demo.Entity.Rate, Demo.rate(sdk)}
      IO.puts("observe-probe: match #{name} " <> outcome(fn -> apply(mod, String.to_atom(op), [ent, data]) end))
    end

    cat = Demo.cat(client(nil))
    Demo.Entity.Cat.load(cat, S.jm(["id", "c2"]))
    IO.puts("observe-probe: match stored " <> outcome(fn -> Demo.Entity.Cat.update(cat, S.jm(["title", "z"])) end))

    spans = S.jt([])
    sinks = S.jt([])
    sdk = client(S.jm(["feature", S.jm([
      "telemetry", S.jm(["active", true, "exporter", fn s -> S.setprop(spans, S.size(spans), s) end]),
      "metrics", S.jm(["active", true, "sink", fn m -> S.setprop(sinks, S.size(sinks), m) end])
    ])]))
    Demo.Entity.Kitten.update(Demo.kitten(sdk), S.jm(["id", "k1", "cat_id", "c1", "title", "b"]))

    try do
      Demo.Entity.Kitten.update(Demo.kitten(sdk), S.jm(["id", "k1", "cat_id", "cX", "title", "b"]))
    rescue
      _ in Demo.Error -> nil
    end

    for i <- 0..(S.size(spans) - 1)//1 do
      span = S.getelem(spans, i)
      IO.puts("observe-probe: span #{S.getprop(span, "traceId")} #{S.getprop(span, "spanId")}")
    end

    if S.size(sinks) > 0 do
      total = S.getprop(S.getelem(sinks, S.size(sinks) - 1), "total")
      IO.puts("observe-probe: sink #{S.size(sinks)} #{S.getprop(total, "count")} #{S.getprop(total, "err")}")
    end

    thrown = :counters.new(1, [])
    boom = fn _ ->
      :counters.add(thrown, 1, 1)
      raise "sink failure"
    end
    failing = client(S.jm(["feature", S.jm([
      "metrics", S.jm(["active", true, "sink", boom]),
      "audit", S.jm(["active", true, "sink", boom]),
      "cost", S.jm(["active", true, "sink", boom]),
      "debug", S.jm(["active", true, "onEntry", boom]),
      "telemetry", S.jm(["active", true, "exporter", boom])
    ])]))
    run = fn -> outcome(fn -> Demo.Entity.Kitten.update(Demo.kitten(failing), S.jm(["id", "k1", "cat_id", "c1", "title", "b"])) end) end
    o1 = run.()
    o2 = run.()
    IO.puts("observe-probe: throwing #{:counters.get(thrown, 1)} #{o1} #{o2}")
  end
end
`


const OCAML_PROBE = String.raw`
open Voxgig_struct
open Sdk_types
open Sdk_helpers

let seed () = Sdk_json.json_read ${JSON.stringify(JSON.stringify(OBSERVE_SEED))}

let client sdkopts = Sdk_client.test_with (jo [("entity", seed ())]) sdkopts

let text v = match v with Str s -> s | Num n -> Printf.sprintf "%.0f" n | _ -> ""

let outcome f =
  match f () with
  | (ent : entity_obj) -> "ok:" ^ text (getp (ent.e_data_get ()) "id")
  | exception Sdk_error_exc e -> string_of_int (Sdk_error.status e)

let () =
  (match Sdk_json.json_read ${JSON.stringify(JSON.stringify(OBSERVE_CASES))} with
   | List r ->
     List.iter (fun c ->
         let at i = getelem c (Num (float_of_int i)) in
         let name = text (at 0) and entity = text (at 1) and op = text (at 2) and data = at 3 in
         let ent = if entity = "kitten" then Sdk_client.kitten (client Noval) Noval
           else Sdk_client.rate (client Noval) Noval in
         let run () = if op = "update" then ent.e_update data (empty_map ()) else ent.e_patch data (empty_map ()) in
         Printf.printf "observe-probe: match %s %s\n%!" name (outcome run)) !r
   | _ -> ());

  let cat = Sdk_client.cat (client Noval) Noval in
  ignore (cat.e_load (jo [("id", Str "c2")]) (empty_map ()));
  Printf.printf "observe-probe: match stored %s\n%!"
    (outcome (fun () -> cat.e_update (jo [("title", Str "z")]) (empty_map ())));

  let spans = ref [] and sinks = ref [] in
  let c = client (jo [("feature", jo [
      ("telemetry", jo [("active", Bool true); ("exporter", vfunc1 (fun s -> spans := !spans @ [s]; Noval))]);
      ("metrics", jo [("active", Bool true); ("sink", vfunc1 (fun m -> sinks := !sinks @ [m]; Noval))])])]) in
  ignore ((Sdk_client.kitten c Noval).e_update
            (jo [("id", Str "k1"); ("cat_id", Str "c1"); ("title", Str "b")]) (empty_map ()));
  (try ignore ((Sdk_client.kitten c Noval).e_update
                 (jo [("id", Str "k1"); ("cat_id", Str "cX"); ("title", Str "b")]) (empty_map ()))
   with Sdk_error_exc _ -> ());
  List.iter (fun span ->
      Printf.printf "observe-probe: span %s %s\n%!" (text (getp span "traceId")) (text (getp span "spanId"))) !spans;
  (match List.rev !sinks with
  | last :: _ ->
    let total = getp last "total" in
    Printf.printf "observe-probe: sink %d %s %s\n%!" (List.length !sinks) (text (getp total "count")) (text (getp total "err"))
  | [] -> ());

  let thrown = ref 0 in
  let boom = vfunc1 (fun _ -> incr thrown; failwith "sink failure") in
  let failing = client (jo [("feature", jo [
      ("metrics", jo [("active", Bool true); ("sink", boom)]);
      ("audit", jo [("active", Bool true); ("sink", boom)]);
      ("cost", jo [("active", Bool true); ("sink", boom)]);
      ("debug", jo [("active", Bool true); ("onEntry", boom)]);
      ("telemetry", jo [("active", Bool true); ("exporter", boom)])])]) in
  let run () = outcome (fun () -> (Sdk_client.kitten failing Noval).e_update
                           (jo [("id", Str "k1"); ("cat_id", Str "c1"); ("title", Str "b")]) (empty_map ())) in
  let o1 = run () in
  let o2 = run () in
  Printf.printf "observe-probe: throwing %d %s %s\n%!" !thrown o1 o2
`


const ZIG_LIT: Lit = {
  str: (s) => JSON.stringify(s),
  map: (p) => 'h.jo(&.{ ' + p.map(([k, v]) => '.{ ' + k + ', ' + (v.startsWith('h.jo') ? v : 'h.vstr(' + v + ')') + ' }').join(', ') + ' })',
}

const ZIG_PROBE = String.raw`
const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");
const h = sdk.h;
const Value = sdk.Value;

fn vnull() Value {
    return Value{ .null = {} };
}

fn client(sdkopts: Value) *sdk.DemoSDK {
    return sdk.test_sdk(h.jo(&.{.{ "entity", ${lit(OBSERVE_SEED, ZIG_LIT)} }}), sdkopts);
}

fn text(v: Value) []const u8 {
    return switch (v) {
        .string => |t| t,
        .integer => |n| std.fmt.allocPrint(h.A(), "{d}", .{n}) catch "",
        else => "",
    };
}

fn outcome(res: anytype) []const u8 {
    return switch (res) {
        .ok => |e| std.fmt.allocPrint(h.A(), "ok:{s}", .{text(h.getp(e.data, "id"))}) catch "",
        .err => |e| std.fmt.allocPrint(h.A(), "{d}", .{e.status}) catch "",
    };
}

var thrown: usize = 0;

// Zig has no exceptions: a failing sink counts the call and returns an error.
fn boom(_: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
    thrown += 1;
    return error.SinkFailure;
}

test "observe probe" {
${OBSERVE_CASES.map(([name, ent, op, data]) => `    std.debug.print("observe-probe: match ${name} {s}\\n", .{outcome(client(vnull()).${ent}(vnull()).${op}(${lit(data, ZIG_LIT)}, h.omap()))});`).join('\n')}

    const cat = client(vnull()).cat(vnull());
    _ = cat.load(h.jo(&.{.{ "id", h.vstr("c2") }}), h.omap());
    std.debug.print("observe-probe: match stored {s}\n", .{outcome(cat.update(h.jo(&.{.{ "title", h.vstr("z") }}), h.omap()))});

    const spans = fh.Collector.new();
    const sinks = fh.Collector.new();
    const c = client(h.jo(&.{.{ "feature", h.jo(&.{
        .{ "telemetry", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "exporter", spans.fn_val() } }) },
        .{ "metrics", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "sink", sinks.fn_val() } }) },
    }) }}));
    _ = c.kitten(vnull()).update(h.jo(&.{ .{ "id", h.vstr("k1") }, .{ "cat_id", h.vstr("c1") }, .{ "title", h.vstr("b") } }), h.omap());
    _ = c.kitten(vnull()).update(h.jo(&.{ .{ "id", h.vstr("k1") }, .{ "cat_id", h.vstr("cX") }, .{ "title", h.vstr("b") } }), h.omap());
    for (0..spans.len()) |i| {
        const span = spans.at(i);
        std.debug.print("observe-probe: span {s} {s}\n", .{ text(h.getp(span, "traceId")), text(h.getp(span, "spanId")) });
    }
    if (sinks.len() > 0) {
        const total = h.getp(sinks.at(sinks.len() - 1), "total");
        std.debug.print("observe-probe: sink {d} {s} {s}\n", .{ sinks.len(), text(h.getp(total, "count")), text(h.getp(total, "err")) });
    }

    const boomv = h.callable(@ptrCast(&thrown), boom);
    const failing = client(h.jo(&.{.{ "feature", h.jo(&.{
        .{ "metrics", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "sink", boomv } }) },
        .{ "audit", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "sink", boomv } }) },
        .{ "cost", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "sink", boomv } }) },
        .{ "debug", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "onEntry", boomv } }) },
        .{ "telemetry", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "exporter", boomv } }) },
    }) }}));
    const o1 = outcome(failing.kitten(vnull()).update(h.jo(&.{ .{ "id", h.vstr("k1") }, .{ "cat_id", h.vstr("c1") }, .{ "title", h.vstr("b") } }), h.omap()));
    const o2 = outcome(failing.kitten(vnull()).update(h.jo(&.{ .{ "id", h.vstr("k1") }, .{ "cat_id", h.vstr("c1") }, .{ "title", h.vstr("b") } }), h.omap()));
    std.debug.print("observe-probe: throwing {d} {s} {s}\n", .{ thrown, o1, o2 });
}
`


const OBSERVE_PROBES: Record<string, string> = {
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
  rust: RUST_PROBE,
  c: C_PROBE,
  cpp: CPP_PROBE,
  clojure: CLOJURE_PROBE,
  elixir: ELIXIR_PROBE,
  ocaml: OCAML_PROBE,
  zig: ZIG_PROBE,
}


export {
  OBSERVE_CASES,
  OBSERVE_EXPECT,
  OBSERVE_MODEL,
  OBSERVE_PROBES,
  OBSERVE_SEED,
  observeOutcomes,
  w3cFailures,
}
