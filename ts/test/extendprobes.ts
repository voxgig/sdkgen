// A live client built with the cache feature and two `extend` stand-ins:
// `station`, active by option, whose `__after__` anchor `test` is absent in
// live mode, and `idle`, which declares itself inactive. The station stand-in
// takes the slot the feature order gives its name, ahead of the transport
// features, and the idle one is not installed, so none of its hooks fire.
const EXTEND_ORDER = 'station cache'

// Each probe prints `extend-probe: <feature names in order> | idle <count>`.
function extendOutcome(out: string): string | undefined {
  return /extend-probe: (.*)/.exec(out)?.[1]?.trim()
}

const EXTEND_EXPECT = EXTEND_ORDER + ' | idle 0'


const NODE_PROBE = `
const { SDK } = require('SDK_MODULE')

let idle = 0
const station = {
  name: 'station', _options: { __after__: 'test' },
  init() {},
}
const idler = {
  name: 'idle', active: false,
  init() { idle++ },
  PostConstruct() { idle++ },
}
const client = new SDK({
  base: 'http://extend.test',
  feature: { cache: { active: true }, station: { active: true } },
  extend: [station, idler],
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

func TestExtendProbe(t *testing.T) {
	idle := 0
	station := &extendProbe{BaseFeature: *sdk.NewBaseFeature()}
	station.Name = "station"
	idler := &extendProbe{BaseFeature: *sdk.NewBaseFeature(), seen: &idle}
	idler.Name = "idle"
	idler.Active = false
	client, err := sdk.NewDemoSDK(map[string]any{
		"base": "http://extend.test",
		"feature": map[string]any{
			"cache":   map[string]any{"active": true},
			"station": map[string]any{"active": true},
		},
		"extend": []any{station, idler},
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
    def __init__(self, name, count):
        self.name = name
        self.count = count
        self.active = not count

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
    'feature': {'cache': {'active': True}, 'station': {'active': True}},
    'extend': [Probe('station', False), Probe('idle', True)],
})
print('extend-probe: %s | idle %d' % (' '.join(
    f.get_name() if hasattr(f, 'get_name') else f.name for f in client.features), idle[0]))
`


const RB_PROBE = String.raw`
require_relative 'Demo_sdk'

$idle = 0

class ExtendProbe
  def initialize(name, count)
    @name = name
    @count = count
  end

  def get_name
    @name
  end

  def get_active
    !@count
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
  'feature' => { 'cache' => { 'active' => true }, 'station' => { 'active' => true } },
  'extend' => [ExtendProbe.new('station', false), ExtendProbe.new('idle', true)],
})
puts "extend-probe: #{client.features.map(&:get_name).join(' ')} | idle #{$idle}"
`


const PHP_PROBE = String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';

$GLOBALS['idle'] = 0;

class ExtendProbe
{
    public function __construct(public string $name, private bool $count)
    {
    }

    public function get_name(): string
    {
        return $this->name;
    }

    public function get_active(): bool
    {
        return !$this->count;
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
    'feature' => ['cache' => ['active' => true], 'station' => ['active' => true]],
    'extend' => [new ExtendProbe('station', false), new ExtendProbe('idle', true)],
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

sub new { my ($class, $name, $count) = @_; return bless { name => $name, count => $count }, $class }
sub get_name { $_[0]->{name} }
sub get_active { $_[0]->{count} ? 0 : 1 }
sub init { my ($self) = @_; $idle++ if $self->{count}; return }
sub PostConstruct { my ($self) = @_; $idle++ if $self->{count}; return }

package main;

my $client = DemoSDK->new({
  base => 'http://extend.test',
  feature => { cache => { active => 1 }, station => { active => 1 } },
  extend => [ExtendProbe->new('station', 0), ExtendProbe->new('idle', 1)],
});
print 'extend-probe: ' . join(' ', map { $_->get_name } @{ $client->{features} })
  . ' | idle ' . $idle . "\n";
`


const EXTEND_PROBES: Record<string, string> = {
  node: NODE_PROBE,
  go: GO_PROBE,
  py: PY_PROBE,
  rb: RB_PROBE,
  php: PHP_PROBE,
  perl: PERL_PROBE,
}


export {
  EXTEND_EXPECT,
  EXTEND_PROBES,
  extendOutcome,
}
