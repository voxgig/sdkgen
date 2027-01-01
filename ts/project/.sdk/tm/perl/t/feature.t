#!perl
# ProjectName SDK feature test
#
# Behavioural tests for the enterprise features shipped with this SDK.
# Each block runs only when its feature is present (see has_feature),
# driving the real generated feature class through an offline miniature of
# the operation pipeline - the same hook order and short-circuit rules as
# the generated entity operations - against a configurable mock transport.
# All timing goes through an injectable virtual clock, so the suite is
# fully deterministic.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Scalar::Util ();
use Cwd ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

# --- Harness ---------------------------------------------------------------

# True when this SDK was generated with the named feature.
sub has_feature {
  my ($name) = @_;
  my $f = ProjectNameConfig::make_config()->{feature};
  return (Voxgig::Struct::ismap($f) && defined $f->{$name}) ? 1 : 0;
}

sub default_method {
  my ($opname) = @_;
  return 'POST' if 'create' eq $opname;
  return 'PATCH' if 'update' eq $opname || 'patch' eq $opname;
  return 'DELETE' if 'remove' eq $opname;
  return 'GET';
}

# Build a transport-shaped response hash the pipeline understands.
sub make_response {
  my ($status, $data, $headers) = @_;
  my $h = {};
  for my $k (keys %{ $headers || {} }) {
    $h->{lc $k} = $headers->{$k};
  }
  return {
    'status' => $status,
    'statusText' => ($status < 400 ? 'OK' : 'ERR'),
    'body' => 'not-used',
    'json' => sub { $data },
    'headers' => $h,
  };
}

# make_response as the SDK's own transport answers: the text it read, and the
# values it parsed from it.
sub make_texted {
  my ($text, $headers) = @_;
  my $res = make_response(200, undef, $headers);
  $res->{body} = $text;
  $res->{json} = ProjectNameUtilities::text_json($text, Voxgig::Struct::parse_json($text));
  $res->{unreadable} = 0;
  return $res;
}

# A response whose body counts the times it is let go, and that count.
sub held {
  my ($status) = @_;
  my $let = { 'released' => 0 };
  my $res = make_response($status, { 'ok' => ($status < 400 ? 1 : 0) });
  $res->{cancel} = sub { $let->{released}++ };
  return ($res, $let);
}

sub default_server {
  return sub {
    my ($fctx, $fullurl, $fetchdef) = @_;
    my $method = uc($fetchdef->{method} || 'GET');
    if ('GET' eq $method) {
      return (make_response(200, { 'ok' => 1, 'method' => $method }), undef);
    }
    return (make_response(200,
      { 'ok' => 1, 'method' => $method, 'echo' => $fetchdef->{body} }), undef);
  };
}

# A recording transport: returns ($server, $calls). The optional reply
# sub maps (n, fetchdef) -> (response, err) tuple.
sub recording_server {
  my ($reply) = @_;
  my $calls = [];
  my $server = sub {
    my ($fctx, $fullurl, $fetchdef) = @_;
    push @$calls, { 'url' => $fullurl, 'fetchdef' => $fetchdef };
    if ($reply) {
      return $reply->(scalar(@$calls), $fetchdef);
    }
    return (make_response(200, { 'ok' => 1, 'n' => scalar(@$calls) }), undef);
  };
  return ($server, $calls);
}

# A deterministic virtual clock: now() advances only when sleep(ms) is
# called, so timing-based features can be asserted without real delays.
{
  package HarnessClock;

  sub new { my ($class, $start) = @_; return bless { time => (defined $start ? $start : 0) }, $class }
  sub time { $_[0]->{time} }
  sub now { my ($c) = @_; return sub { $c->{time} } }
  sub sleeper { my ($c) = @_; return sub { $c->{time} += (defined $_[0] ? $_[0] : 0) } }
  sub advance { $_[0]->{time} += $_[1]; return }
}

{
  package HarnessFakeClient;

  sub new {
    my ($class, $options) = @_;
    return bless { features => [], mode => 'test', options => $options }, $class;
  }

  sub options {
    my ($self) = @_;
    my $out = Voxgig::Struct::clone($self->{options});
    return Voxgig::Struct::ismap($out) ? $out : {};
  }
}

{
  package HarnessFakeEntity;

  sub new { my ($class, $name) = @_; return bless { name => $name }, $class }
  sub get_name { $_[0]->{name} }
}

# A fake client wired with the given features (in init order) plus a mini
# operation pipeline. $features is a list of { name =>, options => }.
{
  package Harness;

  sub new {
    my ($class, $features, %opt) = @_;
    my $self = bless {
      base => (defined $opt{base} ? $opt{base} : 'http://api.test'),
      headers => ($opt{headers} || {}),
      booted => 0,
    }, $class;

    $self->{utility} = ProjectNameUtility->new;
    $self->{utility}{fetcher} = $opt{server} || main::default_server();

    $self->{client} = HarnessFakeClient->new(ProjectNameTestRunner::at_path({
      'base' => $self->{base}, 'headers' => $self->{headers}, 'feature' => {},
    }));

    $self->{rootctx} = $self->{utility}{make_context}->({
      'client' => $self->{client},
      'utility' => $self->{utility},
      'options' => $self->{client}{options},
    }, undef);

    # Instantiate + init the requested features (skipping any not present
    # in this SDK). Features self-gate on options.active.
    for my $fspec (@$features) {
      my $name = $fspec->{name};
      next unless main::has_feature($name);
      my $f = ProjectNameFeatures::make_feature($name);
      my $fopts = { 'active' => Voxgig::Struct::JTRUE(), %{ $fspec->{options} || {} } };
      $self->{client}{options}{feature}{$name} = $fopts;
      $f->init($self->{rootctx}, $fopts);
      push @{ $self->{client}{features} }, $f;
    }

    return $self;
  }

  sub ready {
    my ($self) = @_;
    return if $self->{booted};
    $self->{booted} = 1;
    $self->{utility}{feature_hook}->($self->{rootctx}, 'PostConstruct');
    return;
  }

  sub feature {
    my ($self, $name) = @_;
    for my $f (@{ $self->{client}{features} }) {
      return $f if $f->get_name eq $name;
    }
    return undef;
  }

  # Registers a secret value with the SDK's own clean configuration, as
  # make_options registers a credential.
  sub register_secret {
    my ($self, $value) = @_;
    my $cfg = $self->clean_config;
    $self->{utility}{clean_add}->($self->{rootctx}, $value);
    return $cfg;
  }

  # The SDK's own clean configuration, installed as make_options does.
  sub clean_config {
    my ($self) = @_;
    return $self->{rootctx}{cleancfg}
      ||= ProjectNameCleanSupport::make_config(ProjectNameCleanSupport::clean_defaults());
  }

  sub track {
    my ($self, $key) = @_;
    return $self->{client}{$key};
  }

  # Run one operation through the mini pipeline (mirrors the generated
  # entity op fragment: hook, short-circuit, make*, hook, ...).
  sub op {
    my ($self, %args) = @_;
    my $opname = defined $args{opname} ? $args{opname} : 'load';
    my $entity = defined $args{entity} ? $args{entity} : 'widget';
    my $method = defined $args{method} ? $args{method} : main::default_method($opname);

    my $ctx = $self->{utility}{make_context}->({
      'opname' => $opname,
      'entity' => HarnessFakeEntity->new($entity),
      'ctrl' => ($args{ctrl} || {}),
      'reqmatch' => ($args{reqmatch} || {}),
      'reqdata' => ($args{reqdata} || {}),
    }, $self->{rootctx});
    $ctx->{point} = $args{point} if $args{point};

    $self->fire($ctx, 'PostConstructEntity');

    my $out = eval {
      $self->fire($ctx, 'PrePoint');
      if (Scalar::Util::blessed($ctx->{out}{point})
        && $ctx->{out}{point}->isa('ProjectNameError')) {
        die $ctx->{out}{point};
      }

      $self->fire($ctx, 'PreSpec');
      $ctx->{spec} = ProjectNameSpec->new({
        'method' => $method,
        'base' => $self->{base},
        'path' => (defined $args{path} ? $args{path} : "/$entity"),
        'params' => {},
        'headers' => { %{ $self->{headers} }, %{ $args{headers} || {} } },
        'query' => ($args{query} || {}),
        'body' => $args{body},
        'step' => 'start',
      });

      $self->fire($ctx, 'PreRequest');
      my $url = $self->build_url($ctx->{spec});
      $ctx->{spec}{url} = $url;

      my $body = $ctx->{spec}{body};
      my $fetchdef = {
        'url' => $url,
        'method' => $ctx->{spec}{method},
        'headers' => $ctx->{spec}{headers},
        # Serialised, as make_fetch_def serialises a structured body.
        'body' => Voxgig::Struct::isnode($body) ? Voxgig::Struct::jsonify($body, { indent => 0 }) : $body,
      };
      $fetchdef->{reopen} = $args{reopen} if ref $args{reopen} eq 'CODE';
      $fetchdef->{transfer} = $ctx->{transfer} if ref $ctx->{transfer} eq 'HASH';
      $ctx->{out}{fetchdef} = $fetchdef;
      my ($fetched, $fetch_err) = $self->{utility}{fetcher}->($ctx, $url, $fetchdef);

      $ctx->{response} = Voxgig::Struct::ismap($fetched)
        ? ProjectNameResponse->new($fetched) : undef;
      $self->fire($ctx, 'PreResponse');

      $self->populate_result($ctx, $fetched, $fetch_err);
      $self->fire($ctx, 'PreResult');
      $self->fire($ctx, 'PreDone');

      if ($ctx->{result} && $ctx->{result}{ok}) {
        return { 'ok' => 1, 'data' => $ctx->{result}{resdata},
          'result' => $ctx->{result}, 'ctx' => $ctx };
      }
      my $err = ($ctx->{result} && $ctx->{result}{err})
        || $ctx->make_error('op_failed', 'operation failed');
      die $err;
    };
    if (my $err = $@) {
      if (Scalar::Util::blessed($err) && $err->isa('ProjectNameError')) {
        $ctx->{ctrl}{err} = $err;
        $self->fire($ctx, 'PreUnexpected');
        return { 'ok' => 0, 'error' => $err, 'result' => $ctx->{result}, 'ctx' => $ctx };
      }
      die $err;
    }
    return $out;
  }

  sub fire {
    my ($self, $ctx, $name) = @_;
    $self->{utility}{feature_hook}->($ctx, $name);
    return;
  }

  sub build_url {
    my ($self, $spec) = @_;
    my $q = $spec->{query} || {};
    my @keys = sort grep { defined $q->{$_} } keys %$q;
    my $qs = join('&', map {
      Voxgig::Struct::escurl("$_") . '=' . Voxgig::Struct::escurl("$q->{$_}")
    } @keys);
    return $spec->{base} . $spec->{path} . ('' eq $qs ? '' : "?$qs");
  }

  sub populate_result {
    my ($self, $ctx, $fetched, $fetch_err) = @_;
    my $result = ProjectNameResult->new({});
    $ctx->{result} = $result;

    if ($fetch_err) {
      $result->{err} = $fetch_err;
      return;
    }
    if (!defined $fetched) {
      $result->{err} = $ctx->make_error('op_no_response', 'response: undefined');
      return;
    }

    my $response = $ctx->{response};
    $result->{status} = $response->{status};
    $result->{status_text} = $response->{status_text};
    my $headers = {};
    if (Voxgig::Struct::ismap($response->{headers})) {
      $headers->{lc "$_"} = $response->{headers}{$_} for keys %{ $response->{headers} };
    }
    $result->{headers} = $headers;
    $result->{body} = $response->{json_func}->() if $response->{json_func};
    $result->{resdata} = $result->{body};

    if ($result->{status} >= 400) {
      $result->{err} = $ctx->make_error('request_status',
        "request: $result->{status}: $result->{status_text}");
    }
    $result->{ok} = 1 if !defined $result->{err};
    return;
  }
}

sub harness {
  my ($features, %opt) = @_;
  return Harness->new($features, %opt);
}

sub fspec {
  my ($name, %options) = @_;
  return { 'name' => $name, 'options' => {%options} };
}

sub drain_stream {
  my ($stream) = @_;
  my @seen;
  while (defined(my $item = $stream->())) {
    push @seen, $item;
  }
  return \@seen;
}

# --- Tests -----------------------------------------------------------------

ok(has_feature('test'), 'at least the test feature is present');

# What a feature that lists its records on the client keeps of them. The
# default keeps a thousand.
my @MAX_CASES = ([3, 2, 'max' => 2], [3, 0, 'max' => 0], [1001, 1000]);


# === netsim ===

if (has_feature('netsim')) {
  {
    my $clock = HarnessClock->new;
    my $h = harness([fspec('netsim', 'latency' => 250, 'sleep' => $clock->sleeper)]);
    my $res = $h->op('ctrl' => { 'explain' => {} });
    ok($res->{ok}, 'netsim fixed latency: op ok');
    is($clock->time, 250, 'netsim fixed latency slept 250');
    is($h->track('_netsim')->{calls}, 1, 'netsim tracked 1 call');
  }

  {
    my $clock = HarnessClock->new;
    my $h = harness([fspec('netsim',
      'latency' => { 'min' => 100, 'max' => 300 }, 'seed' => 7,
      'sleep' => $clock->sleeper)]);
    $h->op;
    ok($clock->time >= 100 && $clock->time < 300,
      'netsim ranged latency samples within range (got ' . $clock->time . ')');
  }

  {
    my $clock = HarnessClock->new;
    my $h = harness([fspec('netsim',
      'latency' => { 'min' => 50, 'max' => 50 }, 'sleep' => $clock->sleeper)]);
    $h->op;
    is($clock->time, 50, 'netsim equal min/max latency is exact');
  }

  {
    my $h = harness([fspec('netsim', 'failTimes' => 2, 'failStatus' => 503)]);
    is($h->op->{result}{status}, 503, 'netsim failTimes: first call 503');
    is($h->op->{result}{status}, 503, 'netsim failTimes: second call 503');
    ok($h->op->{ok}, 'netsim failTimes: third call ok');
  }

  {
    my $h = harness([fspec('netsim', 'failEvery' => 2)]);
    ok($h->op->{ok}, 'netsim failEvery: call 1 ok');
    ok(!$h->op->{ok}, 'netsim failEvery: call 2 fails');
    ok($h->op->{ok}, 'netsim failEvery: call 3 ok');
  }

  {
    my $h = harness([fspec('netsim', 'failRate' => 1, 'seed' => 5)]);
    ok(!$h->op->{ok}, 'netsim failRate with a seed is deterministic');
  }

  {
    my $h = harness([fspec('netsim', 'errorTimes' => 1)]);
    is($h->op->{error}{code}, 'netsim_conn', 'netsim errorTimes yields a connection error');
  }

  {
    my $h = harness([fspec('netsim', 'offline' => 1)]);
    is($h->op->{error}{code}, 'netsim_offline', 'netsim offline fails every call');
  }

  {
    my $h = harness([fspec('netsim', 'rateLimitTimes' => 1, 'retryAfter' => 3)]);
    my $res = $h->op;
    is($res->{result}{status}, 429, 'netsim rateLimitTimes returns 429');
    is($res->{result}{headers}{'retry-after'}, '3', 'netsim rateLimitTimes sets retry-after');
  }

  {
    my $h = harness([fspec('netsim', 'active' => 0)]);
    ok($h->op->{ok}, 'netsim inactive: op ok');
    ok(!defined $h->track('_netsim'), 'netsim inactive does not wrap');
  }
}
else { note('feature "netsim" not present in this SDK') }

if (has_feature('netsim')) {
  for my $case (@MAX_CASES) {
    my ($records, $kept, @options) = @$case;
    my $h = harness([fspec('netsim', 'errorTimes' => 1, 'failTimes' => 2, @options)]);
    $h->op for 1 .. $records;
    my $track = $h->track('_netsim');
    is_deeply([$track->{calls}, scalar @{ $track->{applied} }], [$records, $kept],
      "netsim keeps the last $kept of $records records");
    is($track->{applied}[0]{failStatus}, $kept ? 503 : undef, 'netsim drops its oldest record first');
  }
}


# === body faults ===

# The body faults of netsim and of the test feature's net block, one
# implementation behind both: each fetcher is driven on its own answers.
sub body_fault_fetchers {
  my ($net, %opt) = @_;
  my $status = $opt{status} // 200;
  my $inner = sub {
    my @chunks = exists $opt{body} ? () : ('abcde', 'fghij');
    my $res = make_response($status, undef);
    $res->{body} = undef;
    $res->{stream} = exists $opt{body} ? $opt{body} : sub { shift @chunks };
    return ($res, undef);
  };
  my @out;
  if (has_feature('netsim')) {
    my $h = harness([fspec('netsim', %$net)], server => $inner);
    push @out, ['netsim', $h->{rootctx}, $h->{utility}{fetcher}];
  }
  push @out, ['test', harness([])->{rootctx}, ProjectNameTestFeature->new->make_netsim($net, $inner)];
  return @out;
}

my $MOVING = { transfer => { slot => '', direction => 'read' } };

sub drained {
  my ($res) = @_;
  my $got = '';
  my $ok = eval {
    while (defined(my $chunk = $res->{stream}->())) { $got .= $chunk }
    1;
  };
  my $err = $@;
  return [$got, $ok ? undef : (Scalar::Util::blessed($err) && $err->can('code') ? $err->code : "$err")];
}

for my $f (body_fault_fetchers({ body => { cut => { after => 4, times => 1 } } })) {
  my ($name, $ctx, $fetch) = @$f;
  my ($res) = $fetch->($ctx, 'u', $MOVING);
  is($res->{status}, 200, "$name: body cut: the answer arrived");
  is_deeply(drained($res), ['abcd', 'netsim_cut'], "$name: body cut after its bytes");
  is_deeply(drained(($fetch->($ctx, 'u', $MOVING))[0]), ['abcdefghij', undef],
    "$name: body cut: the next answer whole");
}

for my $f (body_fault_fetchers({ body => { corrupt => { at => 6, times => 2 } } })) {
  my ($name, $ctx, $fetch) = @$f;
  my $flipped = 'abcdef' . chr(ord('g') ^ 0xff) . 'hij';
  for my $n (1, 2) {
    is_deeply(drained(($fetch->($ctx, 'u', $MOVING))[0]), [$flipped, undef],
      "$name: body corrupt flips its byte, answer $n");
  }
  is_deeply(drained(($fetch->($ctx, 'u', $MOVING))[0]), ['abcdefghij', undef],
    "$name: body corrupt: the third answer whole");
}

{
  my @slept;
  my $net = { sleep => sub { push @slept, $_[0] }, body => { stall => { after => 3, ms => 250 } } };
  for my $f (body_fault_fetchers($net)) {
    my ($name, $ctx, $fetch) = @$f;
    @slept = ();
    is_deeply(drained(($fetch->($ctx, 'u', $MOVING))[0]), ['abcdefghij', undef],
      "$name: body stall: whole");
    is_deeply(\@slept, [250], "$name: body stall waits through the injected sleep");
  }
}

for my $f (body_fault_fetchers({ body => { cut => { after => 1 } } }, status => 404)) {
  my ($name, $ctx, $fetch) = @$f;
  is_deeply(drained(($fetch->($ctx, 'u', $MOVING))[0]), ['abcdefghij', undef],
    "$name: body fault leaves an error answer untouched");
}
for my $f (body_fault_fetchers({ body => { cut => { after => 1 } } }, body => undef)) {
  my ($name, $ctx, $fetch) = @$f;
  my ($res) = $fetch->($ctx, 'u', $MOVING);
  ok(!defined $res->{stream} && !defined $res->{body}, "$name: body fault leaves an empty answer untouched");
}

for my $f (body_fault_fetchers({ body => { cut => { after => 2, times => -1 } } })) {
  my ($name, $ctx, $fetch) = @$f;
  is_deeply(drained(($fetch->($ctx, 'u', {}))[0]), ['abcdefghij', undef],
    "$name: body fault leaves an answer without a transfer untouched");
  is_deeply(drained(($fetch->($ctx, 'u', $MOVING))[0]), ['ab', 'netsim_cut'],
    "$name: body fault: times -1 counts as 1");
  is_deeply(drained(($fetch->($ctx, 'u', $MOVING))[0]), ['abcdefghij', undef],
    "$name: body fault spent");
}


# === retry ===

if (has_feature('retry')) {
  if (has_feature('netsim')) {
    my $clock = HarnessClock->new;
    my $h = harness([
      fspec('netsim', 'failTimes' => 2, 'failStatus' => 503),
      fspec('retry', 'retries' => 3, 'minDelay' => 10, 'jitter' => 0,
        'sleep' => $clock->sleeper),
    ]);
    ok($h->op->{ok}, 'retry retries transient failures then succeeds');
    is($h->track('_retry')->{attempts}, 2, 'retry tracked 2 attempts');
  }

  if (has_feature('netsim')) {
    my $clock = HarnessClock->new;
    my $h = harness([
      fspec('netsim', 'failTimes' => 9, 'failStatus' => 500),
      fspec('retry', 'retries' => 2, 'minDelay' => 1, 'jitter' => 0,
        'sleep' => $clock->sleeper),
    ]);
    is($h->op->{result}{status}, 500, 'retry gives up after the budget');
  }

  {
    my ($server, $calls) = recording_server(sub { (make_response(404), undef) });
    my $h = harness([fspec('retry', 'retries' => 3, 'minDelay' => 0, 'jitter' => 0)],
      server => $server);
    $h->op;
    is(scalar @$calls, 1, 'retry does not retry a non-retryable status');
  }

  {
    my $clock = HarnessClock->new;
    my ($server, $calls) = recording_server(sub {
      my ($n) = @_;
      return $n < 3
        ? (undef, ProjectNameError->new('boom', 'boom'))
        : (make_response(200, { 'ok' => 1 }), undef);
    });
    my $h = harness([fspec('retry',
      'retries' => 2, 'minDelay' => 1, 'jitter' => 0, 'sleep' => $clock->sleeper)],
      server => $server);
    my $res = $h->op;
    ok($res->{ok}, 'retry retries a transport error tuple');
    is(scalar @$calls, 3, 'retry transport error: 3 calls');
  }

  {
    my $clock = HarnessClock->new;
    my ($server, $calls) = recording_server(sub {
      (undef, ProjectNameError->new('boom', 'boom'));
    });
    my $h = harness([fspec('retry',
      'retries' => 2, 'minDelay' => 1, 'jitter' => 0, 'sleep' => $clock->sleeper)],
      server => $server);
    my $res = $h->op;
    ok(!$res->{ok}, 'retry exhausted transport error surfaces');
    is(scalar @$calls, 3, 'retry exhausted: 3 calls');
  }

  for (['fetch_getonly_block', 1, 0, 0], ['fetch_tls', 1, 0, 0], ['hmac_secret', 1, 0, 0],
       ['request_aborted', 1, 0, 0], ['request_body_encode', 1, 0, 0],
       ['timeout', 3, 2, 3], ['netsim_conn', 3, 2, 3], ['', 3, 2, 3]) {
    my ($code, @want) = @$_;
    my $clock = HarnessClock->new;
    my ($server, $calls) = recording_server(sub {
      (undef, '' eq $code ? "no answer\n" : ProjectNameError->new($code, 'no answer'));
    });
    my $h = harness([fspec('retry',
      'retries' => 2, 'minDelay' => 1, 'jitter' => 0, 'sleep' => $clock->sleeper)],
      server => $server);
    my (undef, $err) = $h->{utility}{fetcher}->($h->{rootctx}, 'http://api.test/w',
      { 'method' => 'GET', 'headers' => {} });
    ok(defined $err, "retry: a failure '$code' is the caller's");
    my $track = $h->track('_retry') || { retries => [] };
    is_deeply([scalar @$calls, scalar @{$track->{retries}}, $clock->time], \@want,
      "retry: a failure '$code' is sent $want[0] time(s)");
  }

  {
    my $clock = HarnessClock->new;
    my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({
      'base' => 'https://127.0.0.1:1', 'auth' => { 'active' => 0 }, 'tls' => { 'fingerprint' => 'none' },
      'feature' => { 'retry' => { 'active' => 1, 'sleep' => $clock->sleeper } } }));
    my $res = $client->direct({ 'path' => '/w' });
    is_deeply([$res->{err}{code}, $clock->time], ['fetch_tls', 0],
      'retry: a fingerprint that is none is refused once');
  }

  if (has_feature('netsim')) {
    my $clock = HarnessClock->new;
    my $h = harness([
      fspec('netsim', 'rateLimitTimes' => 1, 'retryAfter' => 2),
      fspec('retry', 'retries' => 2, 'minDelay' => 10, 'maxDelay' => 60000,
        'jitter' => 0, 'sleep' => $clock->sleeper),
    ]);
    ok($h->op->{ok}, 'retry honours a server retry-after: op ok');
    is($clock->time, 2000, 'retry honours a server retry-after: waited 2000ms');
  }

  for my $case (@MAX_CASES) {
    my ($records, $kept, @options) = @$case;
    my $clock = HarnessClock->new;
    my ($server) = recording_server(sub { (make_response($_[0] <= $records ? 503 : 200, {}), undef) });
    my $h = harness([fspec('retry', 'retries' => $records, 'minDelay' => 1, 'factor' => 1,
      'jitter' => 0, 'sleep' => $clock->sleeper, @options)], server => $server);
    ok($h->op->{ok}, "retry succeeds after $records retries");
    my $track = $h->track('_retry');
    is_deeply([$track->{attempts}, scalar @{ $track->{retries} }], [$records, $kept],
      "retry keeps the last $kept of $records records");
    is($track->{retries}[0]{attempt}, $kept ? 2 : undef, 'retry drops its oldest record first');
  }

  {
    my ($server, $calls) = recording_server(sub { (make_response(503), undef) });
    my $h = harness([fspec('retry', 'active' => 0)], server => $server);
    $h->op;
    is(scalar @$calls, 1, 'retry inactive does not wrap');
  }

  {
    my $clock = HarnessClock->new;
    my @lets;
    my ($server) = recording_server(sub {
      my ($res, $let) = held($_[0] < 3 ? 503 : 200);
      push @lets, $let;
      return ($res, undef);
    });
    my $h = harness([fspec('retry', 'retries' => 3, 'minDelay' => 1, 'jitter' => 0,
      'sleep' => $clock->sleeper)], server => $server);
    ok($h->op->{ok}, 'retry: the third answer is the result');
    my @released = map { $_->{released} } @lets;
    is_deeply(\@released, [1, 1, 0], 'retry: an answer it tries again after is let go once: '
      . 'the answers were let go [' . join(', ', @released) . '] time(s)');
  }

  {
    my ($res, $let) = held(503);
    my $stopped = 0;
    my ($server) = recording_server(sub { ($res, undef) });
    my $h = harness([fspec('retry', 'retries' => 3, 'minDelay' => 1, 'jitter' => 0,
      'sleep' => sub { $stopped = 1 })], server => $server);
    my ($got, $err) = $h->{utility}{fetcher}->($h->{rootctx}, 'http://api.test/x',
      { 'method' => 'GET', 'headers' => {}, 'signal' => sub { $stopped } });
    ok(!defined $got, 'retry: an aborted wait hands on no answer');
    is($err && $err->code, 'request_aborted', 'retry: the wait was aborted');
    is($let->{released}, 1, 'retry: an answer in hand as the wait is aborted is let go once: '
      . "the answer was let go $let->{released} time(s)");
  }
}
else { note('feature "retry" not present in this SDK') }


# === timeout ===

if (has_feature('timeout')) {
  {
    my $clock = HarnessClock->new;
    my $sleeper = $clock->sleeper;
    my $server = sub {
      $sleeper->(80);
      return (make_response(200, { 'ok' => 1 }), undef);
    };
    my $h = harness([fspec('timeout', 'ms' => 10, 'now' => $clock->now)],
      server => $server);
    my $res = $h->op;
    is($res->{error}{code}, 'timeout', 'timeout expires a slow request');
    is($h->track('_timeout')->{count}, 1, 'timeout tracked');
  }

  {
    my $clock = HarnessClock->new;
    my $h = harness([fspec('timeout', 'ms' => 1000, 'now' => $clock->now)]);
    ok($h->op->{ok}, 'timeout passes a fast request through');
  }

  {
    my $h = harness([fspec('timeout', 'ms' => 0)]);
    ok($h->op->{ok}, 'timeout ms=0 disables the timeout');
  }

  {
    my $server = sub {
      require Time::HiRes;
      Time::HiRes::sleep(0.05);
      return (make_response(200, { 'ok' => 1 }), undef);
    };
    my $h = harness([fspec('timeout', 'ms' => 10)], server => $server);
    is($h->op->{error}{code}, 'timeout', 'timeout interrupts a hanging transport');
  }

  {
    my $h = harness([fspec('timeout', 'active' => 0)]);
    ok($h->op->{ok}, 'timeout inactive does not wrap');
  }

  if (has_feature('retry')) {
    require Time::HiRes;
    my $asked = 0;
    # As HTTP::Tiny does, it answers the alarm's die as an error of its own.
    my $server = sub {
      $asked++;
      my $end = Time::HiRes::time() + 5;
      eval { Time::HiRes::sleep(0.005) while Time::HiRes::time() < $end && !$_[2]{signal}->(); 1 };
      return (undef, 'the request was ended');
    };
    my $h = harness([fspec('retry', 'minDelay' => 1), fspec('timeout', 'ms' => 30)], server => $server);
    is($h->op->{error}{code}, 'timeout', 'timeout: a call that a retry goes on with has its deadline');
    is($asked, 1, 'timeout: a deadline ends the retry beneath it');
  }

  {
    require Time::HiRes;
    my $clock = HarnessClock->new;
    my %late = (
      'on its clock' => [{ 'now' => $clock->now }, sub { $clock->advance(80) }],
      # The alarm's die lands in the transport, which answers all the same.
      'as the alarm rings' => [{}, sub { eval { Time::HiRes::sleep(2); 1 } }],
      'past the deadline' => [{}, sub { local $SIG{ALRM} = 'IGNORE'; Time::HiRes::sleep(0.05) }],
    );
    my %released;
    for my $shape (sort keys %late) {
      my ($opts, $wait) = @{ $late{$shape} };
      my ($res, $let) = held(200);
      my $h = harness([fspec('timeout', 'ms' => 10, %$opts)],
        server => sub { $wait->(); return ($res, undef) });
      is($h->op->{error}{code}, 'timeout', "timeout: $shape, the call timed out");
      $released{$shape} = $let->{released};
    }
    is_deeply(\%released, { 'on its clock' => 1, 'as the alarm rings' => 1, 'past the deadline' => 1 },
      'timeout: an answer that comes after the deadline is let go once: the late answers were let go '
        . join(', ', map { "$_ $released{$_}" } sort keys %released) . ' time(s)');
  }

  # The process has one alarm. One that the application set goes on through a
  # call: when it is due, the call's limit, how long the answer takes, and
  # whether the transport ignores alarms.
  SKIP: {
    require Time::HiRes;
    skip('no alarm here', 29) unless $ProjectNameUtilities::ALARM;
    my $rang;
    my $guarded = sub {
      my ($due, $ms, $takes, $deaf) = @_;
      my $h = harness([fspec('timeout', 'ms' => $ms)], server => sub {
        local $SIG{ALRM} = 'IGNORE' if $deaf;
        my $ends = Time::HiRes::time() + $takes;
        # Time::HiRes::sleep goes on for up to a second after a signal.
        while (0 < (my $wait = $ends - Time::HiRes::time())) { select(undef, undef, undef, $wait) }
        return (make_response(200, { 'ok' => 1 }), undef);
      });
      $rang = 0;
      my $began = Time::HiRes::time();
      Time::HiRes::alarm($due);
      my $res = eval { $h->op };
      my $died = $@;
      my $took = Time::HiRes::time() - $began;
      my $left = Time::HiRes::alarm(0);
      return ($res ? $res->{ok} ? 'ok' : $res->{error}{code} : $died, $left, $took);
    };
    my $says = 'timeout, an alarm of the application:';
    local $SIG{ALRM} = sub { $rang++ };

    my ($end, $left, $took) = $guarded->(20, 5000, 0);
    is($end, 'ok', "$says an answer in time passes");
    ok(15 < $left && $left <= 20, "$says it goes on after the call: $left of 20 seconds left");

    ($end, $left) = $guarded->(20, 50, 5);
    is($end, 'timeout', "$says the call has its own limit");
    ok(15 < $left && $left < 20, "$says it goes on after that limit: $left of 20 seconds left");
    is($rang, 0, "$says it did not ring before it was due");

    ($end, $left, $took) = $guarded->(0.1, 400, 5);
    is("$end $rang", 'timeout 1', "$says it rings in the call where it is due first, and the limit holds");
    ok(0.4 <= $took && $took < 4, "$says that limit is no earlier and no later: $took seconds for 0.4");

    ($end) = $guarded->(0.05, 5000, 0.2, 1);
    is("$end $rang", 'ok 1', "$says one that fell due unheard rings after the call");

    for my $deaf (0, 1) {
      local $SIG{ALRM} = sub { $rang++; die "theirs\n" };
      ($end, $left, $took) = $guarded->(0.1, $deaf ? 50 : 5000, $deaf ? 0.2 : 10, $deaf);
      is("$end$rang", "theirs\n1", "$says its handler can end the call" . ($deaf ? ', past the limit too' : ''));
      ok($took < 4, "$says at its own time: $took seconds") unless $deaf;
    }

    {
      local $SIG{ALRM} = sub { $rang++; Time::HiRes::alarm(0.1) };
      ($end, $left) = $guarded->(0.1, 5000, 0.55);
      is($end, 'ok', "$says one its handler sets again leaves the limit alone");
      ok(3 <= $rang && 0 < $left, "$says and rings on, in the call and after it: $rang times, $left seconds left");
    }

    {
      my $again;
      $again = sub { $rang++; $SIG{ALRM} = $again; Time::HiRes::alarm(0.1) };
      local $SIG{ALRM} = $again;
      ($end, $left, $took) = $guarded->(0.1, 350, 5);
      is($end, 'timeout', "$says the limit holds where its handler sets itself anew");
      ok(0.35 <= $took && $took < 4, "$says at the limit: $took seconds for 0.35");
      undef $again;
    }

    {
      my $second = sub { $rang += 10 };
      local $SIG{ALRM} = sub { $rang++; $SIG{ALRM} = $second };
      ($end) = $guarded->(0.05, 5000, 0.2);
      is("$end $rang", 'ok 1', "$says its handler may set another");
      is($SIG{ALRM}, $second, "$says which stands after the call");
    }

    {
      local $SIG{ALRM} = 'IGNORE';
      ($end) = $guarded->(0.05, 5000, 0.2);
      is("$end $SIG{ALRM}", 'ok IGNORE', "$says one it ignores ends nothing");
    }

    {
      no warnings 'once';
      local *main::their_alarm = sub { $rang++ };
      local $SIG{ALRM} = 'their_alarm';
      ($end) = $guarded->(0.05, 5000, 0.2);
      is("$end $rang", 'ok 1', "$says a handler set by its name");
    }

    # In a fetch of its own, the application may guard a call of another client.
    for my $due (0.1, 20) {
      my $h = harness([fspec('timeout', 'ms' => 5000)], server => sub {
        local $SIG{ALRM} = sub { $rang++ };
        ($end, $left) = $guarded->($due, 400, 1 < $due ? 0 : 5);
        return (make_response(200, { 'ok' => 1 }), undef);
      });
      my $res = $h->op;
      is("$end $rang", 1 < $due ? 'ok 0' : 'timeout 1', "$says one set in a callback, due in $due, rings as due");
      ok(1 < $due ? 15 < $left && $left <= 20 : $res->{ok}, "$says and leaves both calls alone: $left seconds left");
    }

    {
      my $h = harness([fspec('timeout', 'ms' => 300)], server => sub {
        {
          local $SIG{ALRM} = 'IGNORE';
          harness([fspec('timeout', 'ms' => 5000)])->op;
        }
        my $ends = Time::HiRes::time() + 5;
        while (0 < (my $wait = $ends - Time::HiRes::time())) { select(undef, undef, undef, $wait) }
        return (make_response(200, { 'ok' => 1 }), undef);
      });
      my $began = Time::HiRes::time();
      $h->op;
      $took = Time::HiRes::time() - $began;
      ok($took < 4, "$says a call in a callback leaves the limit around it: $took seconds for 0.3");
    }

    # A refresh of the secrets feature may outlive the limit of its call. One that the
    # alarm ends is given long, since a busy machine can ring late.
    for my $dies (0, 1) {
      local $SIG{ALRM} = sub { $rang++; die "theirs\n" if $dies };
      $rang = 0;
      my $ends = Time::HiRes::time() + ($dies ? 5 : 1);
      my $refresh = sub { while (0 < (my $wait = $ends - Time::HiRes::time())) { select(undef, undef, undef, $wait) } };
      Time::HiRes::alarm(0.15);
      my $timely = eval {
        ProjectNameUtilities::alarmed(50, { ring => sub { die "limit\n" } }, sub {
          ProjectNameUtilities::alarmed(5000, { ring => sub { die "no answer\n" } }, $refresh, 1);
        });
      };
      $end = defined $timely ? $timely ? 'in time' : 'past the limit' : $@;
      is("$end $rang", $dies ? "theirs\n 1" : 'past the limit 1',
        "$says it rings in a refresh that outlives the limit, " . ($dies ? 'and ends it' : 'which goes on'));
      ok($dies ? Time::HiRes::time() < $ends : Time::HiRes::time() >= $ends, "$says at its time");
    }

    my $pid = fork();
    skip('no fork', 1) unless defined $pid;
    if (0 == $pid) {
      local $SIG{ALRM} = 'DEFAULT';
      $guarded->(0.05, 5000, 5);
      require POSIX;
      POSIX::_exit(0);
    }
    waitpid($pid, 0);
    is($? & 127, 14, "$says one without a handler ends the program");
  }

  # The server answers /quick. It is never done with the others: /still says
  # nothing, /half stops inside its body, and /slow drips it.
  SKIP: {
    my @late = qw(still half slow);
    my $count = 2 * (1 + 2 * @late);
    require IO::Select;
    require IO::Socket::INET;
    require POSIX;
    my $server = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 5, ReuseAddr => 1)
      or skip("no listener: $!", $count);
    my $pid = fork();
    skip('no fork', $count) unless defined $pid;
    if (0 == $pid) {
      local $SIG{PIPE} = 'IGNORE';
      my $head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ";
      my %says = ('quick' => "${head}2\r\n\r\n{}", 'half' => "${head}400\r\n\r\n{", 'slow' => "${head}400\r\n\r\n");
      my $open = IO::Select->new($server);
      my (%slow, $done);
      my $ends = Time::HiRes::time() + 30;
      until ($done || $ends < Time::HiRes::time()) {
        for my $sock ($open->can_read(0.02)) {
          if ($sock == $server) { $open->add($server->accept); next }
          my $text = '';
          sysread($sock, $text, 65536);
          my ($path) = $text =~ m{\A\S+ /(\w+)};
          if (!defined $path) { delete $slow{$sock}; $open->remove($sock); close $sock; next }
          $done = 'stop' eq $path;
          syswrite($sock, $says{$path}) if $says{$path};
          $slow{$sock} = $sock if 'slow' eq $path;
        }
        syswrite($_, ' ') for values %slow;
      }
      # Windows forks a thread, where _exit ends the whole test process.
      $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
    }
    my $port = $server->sockport;
    close $server;

    my $call = sub {
      my ($path, $ms) = @_;
      my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({
        'base' => "http://127.0.0.1:$port", 'auth' => { 'active' => 0 },
        'feature' => { 'timeout' => { 'active' => 1, 'ms' => $ms }, 'retry' => { 'active' => 0 },
          'cache' => { 'active' => 0 } } }));
      my $began = Time::HiRes::time();
      my $res = $client->direct({ 'path' => "/$path", 'method' => 'GET' });
      return ($res, Time::HiRes::time() - $began);
    };
    for my $alarm ("the platform's alarm", 'no alarm') {
      no warnings qw(once prototype redefine);
      local $ProjectNameUtilities::ALARM = 0 if 'no alarm' eq $alarm;
      my ($quick) = $call->('quick', 5000);
      ok($quick->{ok}, "timeout, $alarm: an answer in time passes")
        or diag($quick->{err});
      for my $path (@late) {
        my ($res, $took) = $call->($path, 300);
        is(ref $res->{err} ? $res->{err}{code} : $res->{err}, 'timeout', "timeout, $alarm: /$path ends in the code");
        ok($took < 5, "timeout, $alarm: /$path ends at its deadline: it took " . sprintf('%.1f', $took) . ' seconds');
      }
    }

    my $stop = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $port);
    print {$stop} "GET /stop HTTP/1.0\r\n\r\n" if $stop;
    close $stop if $stop;
    waitpid($pid, 0);
  }
}
else { note('feature "timeout" not present in this SDK') }


# === ratelimit ===

if (has_feature('ratelimit')) {
  {
    my $clock = HarnessClock->new;
    my $h = harness([fspec('ratelimit',
      'rate' => 1, 'burst' => 2, 'now' => $clock->now, 'sleep' => $clock->sleeper)]);
    $h->op;
    $h->op;
    $h->op;
    is($h->track('_ratelimit')->{throttled}, 1, 'ratelimit throttles once the burst is spent');
    ok($clock->time > 0, 'ratelimit waited');
  }

  {
    my $clock = HarnessClock->new;
    my $h = harness([fspec('ratelimit',
      'rate' => 2, 'now' => $clock->now, 'sleep' => $clock->sleeper)]);
    $h->op;
    $h->op;
    $clock->advance(1000); # refill
    $h->op;
    my $track = $h->track('_ratelimit');
    is(($track ? $track->{throttled} : 0), 0,
      'ratelimit burst defaults to rate and refills over time');
  }

  {
    my $h = harness([fspec('ratelimit', 'active' => 0)]);
    ok($h->op->{ok}, 'ratelimit inactive: op ok');
    ok(!defined $h->track('_ratelimit'), 'ratelimit inactive does not wrap');
  }
}
else { note('feature "ratelimit" not present in this SDK') }


# === cache ===

if (has_feature('cache')) {
  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    my $a = $h->op('path' => '/w/1');
    my $b = $h->op('path' => '/w/1');
    is(scalar @$calls, 1, 'cache serves a repeated read from cache');
    is_deeply($a->{data}, $b->{data}, 'cache replay data matches');
    is($h->track('_cache')->{hit}, 1, 'cache tracked 1 hit');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('cache')], server => $server);
    $h->op('opname' => 'create', 'path' => '/w');
    $h->op('opname' => 'create', 'path' => '/w');
    is(scalar @$calls, 2, 'cache does not cache non-GET');
  }

  {
    my ($server, $calls) = recording_server(sub { (make_response(500), undef) });
    my $h = harness([fspec('cache')], server => $server);
    $h->op('path' => '/w');
    $h->op('path' => '/w');
    is(scalar @$calls, 2, 'cache does not cache a non-2xx');
    is($h->track('_cache')->{bypass}, 2, 'cache tracked 2 bypasses');
  }
  {
    my ($server) = recording_server(sub {
      return (make_response(202, { 'n' => $_[0] }, 2 == $_[0] ? {} : { 'Retry-After' => '1' }), undef);
    });
    my $h = harness([fspec('cache')], server => $server);
    is_deeply([map { $h->op('path' => '/w')->{data}{n} } 1 .. 3], [1, 2, 2],
      'cache: an answer that says to ask again is not stored');
    is_deeply($h->track('_cache'), { 'hit' => 1, 'miss' => 1, 'bypass' => 1 }, 'cache counted one of each');
  }

  my $written = sub { Voxgig::Struct::jsonify($_[0], { 'indent' => 0 }) };

  {
    my $text = '{"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,"none":null,"empty":[],"bare":{}}';
    my ($server, $calls) = recording_server(sub { (make_texted($text), undef) });
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    my $miss = $h->op('path' => '/w/1');
    my $hit = $h->op('path' => '/w/1');
    for my $answer ($miss, $hit) {
      my $seen = $answer->{data};
      is($written->($seen), $text, 'cache: an answer holds the values of its text');
      $seen->{list}[1]{deep} = 'changed';
      $seen->{id} = 'changed';
      is($written->($h->op('path' => '/w/1')->{data}), $text, 'cache: a change to one answer reaches no later one');
    }
    is(scalar @$calls, 1, 'cache: each of those was a hit');
    is($hit->{ctx}{response}{body}, $text, 'cache: a hit gives the text');
    for my $entry (values %{ $h->feature('cache')->{store} }) {
      is($entry->{snapshot}{data}, undef, 'cache: the entry holds no parsed body beside the text');
      is($entry->{size}, length($text), 'cache: the entry counts its text');
    }
  }

  {
    my $text = "\xEF\xBB\xBF" . '{"id":"w1"}';
    my ($server, $calls) = recording_server(sub {
      my $res = make_texted('{"id":"w1"}');
      $res->{body} = $text;
      return ($res, undef);
    });
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    for my $which ('the miss', 'a hit') {
      my $answer = $h->op('path' => '/w/1');
      is($written->($answer->{data}), '{"id":"w1"}', "cache: $which is read past a byte-order mark");
      is($answer->{ctx}{response}{body}, $text, "cache: the text of $which keeps its byte-order mark");
    }
    is(scalar @$calls, 1, 'cache: that took one call');
    is($h->feature('cache')->{size}, length($text), 'cache: the entry is the marked text alone');
  }

  # Read from its text, the count would be a number.
  for my $text ('not-used', '{"id":"w1","count":3,"list":[1,{"deep":true}]}') {
    my $made = sub {
      Voxgig::Struct::jm('id' => 'w1', 'count' => '3', 'list' => [1, Voxgig::Struct::jm('deep' => Voxgig::Struct::JTRUE())])
    };
    my $want = $written->($made->());
    my $seed = $made->();
    my ($server, $calls) = recording_server(sub {
      my $res = make_response(200, $seed);
      $res->{body} = $text;
      return ($res, undef);
    });
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    for my $n (1, 2) {
      my $seen = $h->op('path' => '/w/1')->{data};
      is($written->($seen), $want, "cache: answer $n holds the values the transport gave");
      $seen->{list}[1]{deep} = 'changed';
      $seen->{id} = 'changed';
      is($written->($seed), $want, "cache: a change to answer $n does not reach the transport's own value");
    }
    $seed->{id} = 'theirs';
    is($written->($h->op('path' => '/w/1')->{data}), $want, 'cache: the entry holds a copy of its own');
    is(scalar @$calls, 1, 'cache: values are stored');
  }

  # A plain hash has no order that the text could lose.
  for my $case ([{ 'a' => 2, 'b' => 1 }, 0], [{ 'b' => 1 }, 1], [{ 'a' => 2, 'b' => 1, 'c' => 3 }, 1]) {
    my ($given, $valued) = @$case;
    my $names = CORE::join(',', sort keys %$given);
    my ($server, $calls) = recording_server(sub {
      my $res = make_texted('{"b":1,"a":2}');
      $res->{json} = sub { $given };
      return ($res, undef);
    });
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    is_deeply($h->op('path' => '/w/1')->{data}, $given, "cache gives a plain hash of $names: answer $_") for 1, 2;
    is(scalar @$calls, 1, "cache gives a plain hash of $names: 1 call");
    is($_->{snapshot}{valued}, $valued, "cache keeps the values of $names beside the text: $valued")
      for values %{ $h->feature('cache')->{store} };
  }

  for my $case (
    ['in place', sub { $_[0]{json}->()->{name} = 'ours' }],
    ['its own json', sub { $_[0]{json} = sub { Voxgig::Struct::jm('id' => 'w1', 'name' => 'ours') } }],
    ['in place, once read', sub {
      my $read = $_[0]{json};
      $_[0]{json} = sub { my $data = $read->(); $data->{name} = 'ours'; return $data };
    }],
  ) {
    my ($how, $change) = @$case;
    my ($server, $calls) = recording_server(sub {
      my $res = make_texted('{"id":"w1","name":"theirs"}');
      $change->($res);
      return ($res, undef);
    });
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    is($written->($h->op('path' => '/w/1')->{data}), '{"id":"w1","name":"ours"}',
      "cache keeps what a wrapper beneath it changed, $how: answer $_") for 1, 2;
    is(scalar @$calls, 1, "cache keeps what a wrapper beneath it changed, $how: 1 call");
  }

  # No JSON, so that a reading of it shows.
  {
    my $value = { 'id' => 'w1' };
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => sub {
      my $res = make_response(200);
      $res->{body} = 'unread';
      $res->{json} = ProjectNameUtilities::text_json('unread', $value);
      return ($res, undef);
    });
    is($h->op('path' => '/w/1')->{data}, $value, 'cache: a miss takes the value the transport read');
    is_deeply([map { $_->{size} } values %{ $h->feature('cache')->{store} }], [6], 'cache: a miss reads no text');
  }

  for my $case (
    ['a text over the bound', make_texted('"' . ('x' x 99) . '"'), 0],
    ['an answer of no lifetime', make_texted('"x"', { 'cache-control' => 'no-store' }), 0],
    # How long values are shows only once they are read.
    ['values over the bound', make_response(200, 'x' x 99), 1],
  ) {
    my ($what, $res, $reads) = @$case;
    my $want = $res->{json}->();
    my $seen = 0;
    $res->{json} = sub { $seen++; $want };
    my $h = harness([fspec('cache', 'ttl' => 10000, 'size' => { 'max' => 100 })], server => sub { ($res, undef) });
    my ($out, $err) = $h->{utility}{fetcher}->($h->{rootctx}, 'http://api.test/w/1', { 'method' => 'GET' });
    is($seen, $reads, "cache reads $what $reads time(s)");
    is($out->{json}->(), $want, "cache hands on $what");
    is($h->track('_cache')->{bypass}, 1, "cache passes by $what");
    is(scalar keys %{ $h->feature('cache')->{store} }, 0, "cache does not store $what");
  }

  for my $max (0, -1) {
    my ($server) = recording_server(sub { (make_texted('"' . $_[0] . '"'), undef) });
    my $h = harness([fspec('cache', 'max' => $max)], server => $server);
    is_deeply([$h->op->{data}, $h->op->{data}], ['1', '2'], "cache with a max of $max reads each time");
    is_deeply($h->track('_cache'), { 'hit' => 0, 'miss' => 0, 'bypass' => 2 },
      "cache with a max of $max passes each by");
    is(scalar keys %{ $h->feature('cache')->{store} }, 0, "cache stores nothing at a max of $max");
  }

  {
    my %sizes = ('/a' => 40, '/b' => 40, '/c' => 40, '/large' => 90, '/over' => 101);
    my $calls = 0;
    my $h = harness([fspec('cache', 'ttl' => 10000, 'size' => { 'max' => 100 })], server => sub {
      my ($fctx, $url) = @_;
      $calls++;
      (my $path = $url) =~ s{^http://api\.test}{};
      return (make_texted('"' . ('x' x ($sizes{$path} - 2)) . '"'), undef);
    });
    my $n = 0;
    for my $step (
      ['/a', 1, 40], ['/b', 2, 80],
      # The oldest goes, and the two newest stay.
      ['/c', 3, 80], ['/b', 3, 80], ['/c', 3, 80],
      # Longer than the bound by itself: handed on whole, and nothing goes.
      ['/over', 4, 80], ['/b', 4, 80],
      ['/large', 5, 90], ['/large', 5, 90], ['/b', 6, 40],
    ) {
      my ($path, $wanted, $total) = @$step;
      $n++;
      my $data = $h->op('path' => $path)->{data};
      is_deeply([length($data), $calls, $h->feature('cache')->{size}], [$sizes{$path} - 2, $wanted, $total],
        "cache bounds the text of the store: read $n, $path");
    }
    is($h->track('_cache')->{bypass}, 1, 'cache bounds the text of the store: 1 passed by');
  }

  {
    my $clock = HarnessClock->new;
    my ($server) = recording_server(sub {
      ((9 == $_[0] ? make_response(500) : make_texted(qq("$_[0]"))), undef) });
    my $h = harness([fspec('cache', 'ttl' => 10000, 'max' => 2, 'now' => $clock->now)], server => $server);
    for my $step (
      ['load', '/a', 0, 3],
      ['load', '/a', 20000, 3], # replaces the expired one
      ['load', '/b', 0, 6],
      ['load', '/c', 0, 6], # evicts /a
      ['update', '/b', 0, 3],
      ['update', '/c', 0, 0],
      ['load', '/d', 0, 3],
      ['load', '/e', 20000, 6],
      ['load', '/d', 0, 3], # expired, and the read then failed
    ) {
      my ($opname, $path, $wait, $total) = @$step;
      $clock->advance($wait);
      $h->op('opname' => $opname, 'path' => $path);
      is($h->feature('cache')->{size}, $total, "cache: an entry gives its text back: $opname $path");
    }
  }

  {
    my @sent;
    my ($server, $calls) = recording_server(sub {
      my ($n) = @_;
      my $res = make_response(200, undef, { 'content-type' => 'audio/wav' });
      $res->{body} = "RIFF$n";
      push @sent, $res;
      return ($res, undef);
    });
    my $h = harness([fspec('cache')], server => $server);
    my $a = $h->op('path' => '/w/1/audio')->{ctx}{response};
    my $b = $h->op('path' => '/w/1/audio')->{ctx}{response};
    my $same = sub {
      my ($res, $sent) = @_;
      return Scalar::Util::refaddr($res->{json_func}) == Scalar::Util::refaddr($sent->{json})
        && Scalar::Util::refaddr($res->{headers}) == Scalar::Util::refaddr($sent->{headers})
        && $res->{body} eq $sent->{body};
    };
    is(scalar @$calls, 2, 'cache: a body that declares another type than JSON is not stored');
    ok($same->($a, $sent[0]), 'cache: the transport response is handed on, not a copy it read');
    ok($same->($b, $sent[1]), 'cache: the second read hands on its own response');
    is($h->track('_cache')->{bypass}, 2, 'cache: a body that is not JSON passes by');
  }

  {
    my ($server, $calls) = recording_server(sub {
      return (make_texted(qq({"url":"https://files.example.test/e1?sig=$_[0]"})), undef);
    });
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    my $load = sub { $h->op('path' => '/episode/e1/audio-link', 'point' => $_[0])->{data}{url} };

    my $linked = { 'links' => [{ 'url' => 'url', 'slot' => 'audio', 'dir' => 'read' }] };
    is($load->($linked), "https://files.example.test/e1?sig=$_",
      "cache: a link to a file is asked for each time: $_") for 1, 2;
    is_deeply($h->track('_cache'), { 'hit' => 0, 'miss' => 0, 'bypass' => 2 }, 'cache: a link passes by');
    is(scalar keys %{ $h->feature('cache')->{store} }, 0, 'cache: a link is not stored');

    # Another point's answer is stored as before.
    is($load->({}), $load->({}), 'cache: another answer is stored');
    is(scalar @$calls, 3, 'cache: another answer is asked for once');
  }

  {
    my %shapes;
    for my $shape (['no reader', 0, undef], ['a null body', 1, undef], ['read by its json', 1, undef],
      ['another type than json', 0, 'audio/wav']) {
      my ($name, $reads, $mtype) = @$shape;
      my ($res, $let) = held(200);
      delete $res->{json} unless $reads;
      $res->{body} = undef if 'a null body' eq $name;
      $res->{headers} = { 'content-type' => $mtype } if defined $mtype;
      my ($server) = recording_server(sub { ($res, undef) });
      harness([fspec('cache')], server => $server)->op('path' => '/w/1');
      $shapes{$name} = $let->{released};
    }
    is_deeply(\%shapes,
      { 'no reader' => 1, 'a null body' => 1, 'read by its json' => 0, 'another type than json' => 0 },
      'cache: an answer the replay stands in for, its body unread, is let go once: '
      . join(', ', map { "$_ $shapes{$_}" } sort keys %shapes));
  }

  {
    my $clock = HarnessClock->new;
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('cache', 'ttl' => 1000, 'now' => $clock->now)],
      server => $server);
    $h->op('path' => '/w');
    $clock->advance(1500);
    $h->op('path' => '/w');
    is(scalar @$calls, 2, 'cache refetches after the ttl');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('cache', 'ttl' => 10000, 'max' => 1)], server => $server);
    $h->op('path' => '/a');
    $h->op('path' => '/b'); # evicts /a
    $h->op('path' => '/a'); # miss again
    is(scalar @$calls, 3, 'cache evicts the oldest entry past max');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('cache', 'active' => 0)], server => $server);
    $h->op('path' => '/x');
    $h->op('path' => '/x');
    is(scalar @$calls, 2, 'cache inactive does not wrap');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    $h->op('path' => '/w/1', 'headers' => { 'x-tenant' => 'tenant-a' });
    $h->op('path' => '/w/1', 'headers' => { 'X-Tenant' => 'tenant-b' });
    is(scalar @$calls, 2, 'cache keys on the request headers');
    $h->op('path' => '/w/1', 'headers' => { 'x-tenant' => 'tenant-b' });
    is(scalar @$calls, 2, 'cache shares an entry between the same headers');
    $h->op('path' => '/w/1', 'headers' => { 'x-tenant' => ['a', $_] }) for qw(b c c);
    is(scalar @$calls, 4, 'cache tells a list in a header from another');
  }

  # A feature, the names it gives its headers, and a header of the caller's.
  for my $case (
    ['clienttrack', {}, 'X-Client-Id'],
    ['clienttrack', { 'request' => 'X-Call' }, 'X-Request-Id'],
    ['telemetry', {}, 'X-Mine'],
    ['telemetry', { 'trace' => 'X-A', 'span' => 'X-B', 'parent' => 'X-C' }, 'traceparent'],
  ) {
    my ($name, $headers, $own) = @$case;
    next unless has_feature($name);
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('cache', 'ttl' => 10000), fspec($name, 'headers' => $headers)],
      server => $server);
    my @sent;
    for my $mine ({}, {}, { $own => 'a' }, { $own => 'b' }, { $own => 'b' }) {
      $h->op('path' => '/w/1', 'headers' => $mine);
      push @sent, scalar @$calls;
    }
    is_deeply(\@sent, [1, 1, 2, 3, 3],
      "cache: a header $name writes anew for each call stays out of the key, $own does not");
  }

  if (has_feature('idempotency')) {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('cache', 'methods' => ['GET', 'POST']), fspec('idempotency')],
      server => $server);
    $h->op('opname' => 'create', 'path' => '/w') for 1, 2;
    is(scalar @$calls, 2, 'cache: idempotency keys keep two equal writes apart');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    my @paths = ('/w/1', '/w', '/w/1/part', '/other/1', '/w/2');
    $h->op('path' => $_) for @paths;
    $h->op('opname' => 'update', 'method' => 'PUT', 'path' => '/w/1');
    $h->op('path' => $_) for @paths;
    is(scalar @$calls, 9, 'cache write drops its collection');
    is($h->track('_cache')->{hit}, 2, 'cache write keeps another entity');
  }

  for my $control ('no-store', 'private', 'No-Cache', 'max-age=60, private') {
    my ($server, $calls) = recording_server(sub {
      (make_response(200, { 'ok' => 1 }, { 'Cache-Control' => $control }), undef) });
    my $h = harness([fspec('cache', 'ttl' => 10000)], server => $server);
    $h->op('path' => '/w');
    $h->op('path' => '/w');
    is(scalar @$calls, 2, "cache does not store $control");
  }

  {
    my $clock = HarnessClock->new;
    my ($server, $calls) = recording_server(sub {
      (make_response(200, { 'ok' => 1 }, { 'cache-control' => 'max-age=1' }), undef) });
    my $h = harness([fspec('cache', 'ttl' => 10000, 'now' => $clock->now)],
      server => $server);
    $h->op('path' => '/w');
    $clock->advance(500);
    $h->op('path' => '/w');
    is(scalar @$calls, 1, 'cache serves inside max-age');
    $clock->advance(600);
    $h->op('path' => '/w');
    is(scalar @$calls, 2, 'cache max-age caps the ttl');
  }
}
else { note('feature "cache" not present in this SDK') }


# === idempotency ===

if (has_feature('idempotency')) {
  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('idempotency')], server => $server);
    $h->op('opname' => 'create', 'path' => '/w');
    ok(defined $calls->[0]{fetchdef}{headers}{'Idempotency-Key'},
      'idempotency adds a key to mutating ops');
    is($h->track('_idempotency')->{issued}, 1, 'idempotency tracked 1 issued');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('idempotency')], server => $server);
    $h->op('opname' => 'act', 'method' => 'PUT', 'path' => '/w');
    ok(defined $calls->[0]{fetchdef}{headers}{'Idempotency-Key'},
      'idempotency adds a key based on http method');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('idempotency')], server => $server);
    $h->op('path' => '/w/1');
    ok(!defined $calls->[0]{fetchdef}{headers}{'Idempotency-Key'},
      'idempotency leaves reads untouched');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('idempotency', 'header' => 'X-Idem')], server => $server);
    $h->op('opname' => 'create', 'path' => '/w', 'headers' => { 'X-Idem' => 'caller-1' });
    is($calls->[0]{fetchdef}{headers}{'X-Idem'}, 'caller-1',
      'idempotency preserves a caller key and custom header');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('idempotency', 'keygen' => sub { 'K1' })], server => $server);
    $h->op('opname' => 'create', 'path' => '/w');
    is($calls->[0]{fetchdef}{headers}{'Idempotency-Key'}, 'K1',
      'idempotency injected keygen');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('idempotency', 'header' => '')], server => $server);
    $h->op('opname' => 'create', 'path' => '/w');
    ok(defined $calls->[0]{fetchdef}{headers}{'Idempotency-Key'},
      'idempotency reads an empty header option as the default');
    ok(ProjectNameUtilities::idempotent($h->{rootctx},
      { 'method' => 'POST', 'headers' => { 'Idempotency-Key' => 'k1' } }),
      'a transfer reads an empty header option as the default');
  }

  if (has_feature('clienttrack')) {
    my @seen;
    for (1 .. 2) {
      srand(42);
      my ($server, $calls) = recording_server();
      my $h = harness([fspec('idempotency'), fspec('clienttrack')], server => $server);
      $h->op('opname' => 'create', 'path' => '/w');
      push @seen, @{ $calls->[0]{fetchdef}{headers} }{ 'Idempotency-Key', 'X-Client-Id', 'X-Request-Id' };
    }
    srand();
    my %apart = map { $_ => 1 } @seen;
    is(scalar(keys %apart), 6, 'idempotency keys and client ids do not follow a seed');
    like($seen[0], qr/^[0-9a-f]{24}\z/, 'an idempotency key has 24 hex digits');
    like($seen[1], qr/^s-[0-9a-f]{18}\z/, 'a client id has 18 hex digits');
    like($seen[2], qr/^r-[0-9a-f]{18}\z/, 'a request id has 18 hex digits');
  }
  else { note('feature "clienttrack" not present in this SDK') }
}
else { note('feature "idempotency" not present in this SDK') }


# === rbac ===

if (has_feature('rbac')) {
  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('rbac',
      'rules' => { 'widget.remove' => 'admin' }, 'permissions' => [])],
      server => $server);
    my $res = $h->op('opname' => 'remove', 'path' => '/w/1');
    is($res->{error}{code}, 'rbac_denied', 'rbac denies');
    is(scalar @$calls, 0, 'rbac denies before any network call');
    is($h->track('_rbac')->{denied}, 1, 'rbac tracked 1 denial');
  }

  {
    my $h = harness([fspec('rbac',
      'rules' => { 'widget.remove' => 'admin' }, 'permissions' => ['admin'])]);
    ok($h->op('opname' => 'remove', 'path' => '/w/1')->{ok},
      'rbac allows a held permission');
    is($h->track('_rbac')->{allowed}, 1, 'rbac tracked 1 allow');
  }

  {
    my $h = harness([fspec('rbac',
      'rules' => { 'load' => 'read' }, 'permissions' => ['*'])]);
    ok($h->op->{ok}, 'rbac rule by op name and wildcard grant');
  }

  {
    my $allow = harness([fspec('rbac', 'permissions' => [])]);
    ok($allow->op->{ok}, 'rbac no rule allows by default');
    my $deny = harness([fspec('rbac', 'deny' => 1, 'permissions' => [])]);
    is($deny->op->{error}{code}, 'rbac_denied', 'rbac deny=true blocks by default');
  }
}
else { note('feature "rbac" not present in this SDK') }


# === metrics ===

if (has_feature('metrics')) {
  if (has_feature('netsim')) {
    my $h = harness([
      fspec('netsim', 'failTimes' => 1, 'failStatus' => 500),
      fspec('metrics'),
    ]);
    $h->op;
    $h->op;
    $h->op('opname' => 'list');
    my $m = $h->track('_metrics');
    is($m->{total}{count}, 3, 'metrics total count');
    is($m->{total}{ok}, 2, 'metrics total ok');
    is($m->{total}{err}, 1, 'metrics total err');
    is($m->{ops}{'widget.load'}{count}, 2, 'metrics per-op count');
  }

  {
    my $t = 0;
    my $h = harness([fspec('metrics', 'now' => sub { $t += 10 })]);
    $h->op;
    my $m = $h->track('_metrics');
    is($m->{total}{count}, 1, 'metrics injected clock count');
    is($m->{total}{totalMs}, 10, 'metrics injected clock totalMs');
    is($m->{total}{maxMs}, 10, 'metrics injected clock maxMs');
  }
}
else { note('feature "metrics" not present in this SDK') }


# === sensitive names ===
# clean masks a value by the name of its field, and an operation or an actor
# is no field: a name holding a sensitive word reaches the sink in full.

if (has_feature('metrics')) {
  my $seen = [];
  my $h = harness([fspec('metrics', 'sink' => sub { push @$seen, $_[0] })]);
  $h->op('entity' => 'api_key_scope', 'opname' => 'list');
  $h->op('entity' => 'token');
  is(scalar(@$seen), 2, 'sensitive names metrics: one sink call per operation');
  is($seen->[1]{ops}{'api_key_scope.list'}{count}, 1,
    'sensitive names metrics: an api_key_scope operation keeps its counters');
  is($seen->[1]{ops}{'token.load'}{count}, 1,
    'sensitive names metrics: a token operation keeps its counters');
  is($seen->[1]{total}{count}, 2, 'sensitive names metrics: total');
}

if (has_feature('cost')) {
  my $sink = [];
  my $h = harness([fspec('cost', 'unit' => 1, 'sink' => sub { push @$sink, $_[0] })]);
  $h->op('entity' => 'api_key_scope', 'opname' => 'list', 'ctrl' => { 'actor' => 'token-bot' });
  is($sink->[0]{entity}, 'api_key_scope', 'sensitive names cost: the sink names the entity');
  is($sink->[0]{actor}, 'token-bot', 'sensitive names cost: the sink names the actor');
  my $cost = $h->track('_cost');
  is_deeply($cost->{ops}{'api_key_scope.list'}, { 'calls' => 1, 'amount' => 1 },
    'sensitive names cost: the operation');
  is_deeply($cost->{actors}{'token-bot'}, { 'calls' => 1, 'amount' => 1 },
    'sensitive names cost: the actor');
}


# === telemetry ===

if (has_feature('telemetry')) {
  {
    my ($server, $calls) = recording_server();
    my $spans = [];
    my $h = harness([fspec('telemetry', 'exporter' => sub { push @$spans, $_[0] })],
      server => $server);
    my $res = $h->op;
    ok($res->{ok}, 'telemetry op ok');
    my $t = $h->track('_telemetry');
    is(scalar @{ $t->{spans} }, 1, 'telemetry recorded 1 span');
    is(scalar @$spans, 1, 'telemetry exporter invoked');
    my $sent = $calls->[0]{fetchdef}{headers};
    is($sent->{'X-Trace-Id'}, $t->{spans}[0]{traceId}, 'telemetry propagates trace id');
    like($sent->{traceparent}, qr/^00-.+-.+-01$/, 'telemetry traceparent format');
  }

  if (has_feature('netsim')) {
    my $h = harness([
      fspec('netsim', 'failTimes' => 1, 'failStatus' => 500),
      fspec('telemetry'),
    ]);
    $h->op;
    my $t = $h->track('_telemetry');
    ok(!$t->{spans}[0]{ok}, 'telemetry records a failed span on error');
    is($t->{active}, 0, 'telemetry no active spans left');
  }

  for my $case (@MAX_CASES) {
    my ($records, $kept, @options) = @$case;
    my $exported = 0;
    my $h = harness([fspec('telemetry', 'exporter' => sub { $exported++ }, @options)]);
    $h->op('entity' => "w$_") for 1 .. $records;
    my $track = $h->track('_telemetry');
    is_deeply([$exported, scalar @{ $track->{spans} }, $track->{active}], [$records, $kept, 0],
      "telemetry keeps the last $kept of $records spans");
    is($track->{spans}[0]{name}, $kept ? 'w2.load' : undef, 'telemetry drops its oldest span first');
  }

  {
    my $h = harness([fspec('telemetry',
      'idgen' => sub { "$_[0]-X" }, 'now' => sub { 5 })]);
    $h->op;
    my $span = $h->track('_telemetry')->{spans}[0];
    is($span->{traceId}, 'trace-X', 'telemetry injected idgen');
    is($span->{durationMs}, 0, 'telemetry injected clock duration');
  }
}
else { note('feature "telemetry" not present in this SDK') }


# === debug ===

if (has_feature('debug')) {
  {
    my $seen = [];
    my $h = harness([fspec('debug', 'max' => 1, 'onEntry' => sub { push @$seen, $_[0] })]);
    $h->op('headers' => { 'authorization' => 'Bearer secret' });
    $h->op('opname' => 'list');
    my $entries = $h->track('_debug')->{entries};
    is(scalar @$entries, 1, 'debug ring buffer capped at max');
    is(scalar @$seen, 2, 'debug onEntry saw each op');
    # Masked by the SDK's own clean rule (authorization is a clean.keys
    # name), which the feature's redact list now sits on top of.
    is($seen->[0]{headers}{authorization}, '[redacted]', 'debug redacts authorization');
  }

  for my $max (0, -1) {
    my $seen = [];
    my $h = harness([fspec('debug', 'max' => $max, 'onEntry' => sub { push @$seen, $_[0] })]);
    $h->op;
    $h->op('opname' => 'list');
    is_deeply([scalar @{ $h->track('_debug')->{entries} }, scalar @$seen], [0, 2],
      "debug keeps nothing at a max of $max");
  }

  if (has_feature('netsim')) {
    my $h = harness([
      fspec('netsim', 'failTimes' => 1, 'failStatus' => 500),
      fspec('debug'),
    ]);
    $h->op;
    my $entry = $h->track('_debug')->{entries}[0];
    ok(!$entry->{ok}, 'debug captures failures: not ok');
    is($entry->{status}, 500, 'debug captures failures: status');
  }

  {
    my $h = harness([fspec('debug', 'now' => sub { 7 }, 'redact' => ['x-secret'])]);
    $h->op('headers' => { 'x-secret' => 'hide', 'x-ok' => 'show' });
    my $entry = $h->track('_debug')->{entries}[0];
    is($entry->{headers}{'x-secret'}, '[redacted]', 'debug custom redact');
    is($entry->{headers}{'x-ok'}, 'show', 'debug leaves other headers');
  }

  {
    my $off = harness([fspec('debug')]);
    $off->op;
    ok(!exists $off->track('_debug')->{entries}[0]{trace}, 'debug trace is off by default');

    my $h = harness([fspec('debug', 'trace' => 1)]);
    $h->op('opname' => 'create', 'reqdata' => { 'name' => 'w1' }, 'query' => { 'q' => 'x' },
      'body' => { 'name' => 'w1' },
      'headers' => { 'authorization' => 'Bearer secret', 'x-plain' => 'kept' });
    my $trace = $h->track('_debug')->{entries}[0]{trace};
    is($trace->{context}{op}, 'create', 'debug trace context op');
    is_deeply($trace->{context}{reqdata}, ['name'], 'debug trace context reqdata keys');
    is($trace->{spec}{method}, 'POST', 'debug trace spec method');
    is_deeply($trace->{spec}{query}, { 'q' => 'x' }, 'debug trace spec query');
    is_deeply($trace->{spec}{body}, { 'name' => 'w1' }, 'debug trace spec body');
    is($trace->{spec}{headers}{authorization}, '[redacted]', 'debug trace spec headers redacted');
    is($trace->{fetchdef}{method}, 'POST', 'debug trace fetchdef method');
    like($trace->{fetchdef}{url}, qr/q=x/, 'debug trace fetchdef url');
    is($trace->{fetchdef}{headers}{'x-plain'}, 'kept', 'debug trace fetchdef headers');
  }

  {
    require Data::Dumper;
    my $field = 'CANARY-PW-j4k8m2n6p0';
    my $seen = [];
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('debug', 'trace' => 1, 'onEntry' => sub { push @$seen, $_[0] })],
      server => $server);
    my $data = { 'name' => 'w1', 'password' => $field };
    $h->op('opname' => 'create', 'reqdata' => $data, 'body' => $data);
    my $sent = $calls->[0]{fetchdef}{body};
    ok(defined $sent && !ref $sent && index($sent, $field) >= 0,
      'debug trace: the transport was handed the field');
    for my $out ($h->track('_debug')->{entries}, @$seen) {
      unlike(Data::Dumper->new([$out])->Indent(0)->Terse(1)->Dump, qr/\Q$field\E/,
        'debug trace: a field under a sensitive name never leaves');
    }
    my $fetchdef = $h->track('_debug')->{entries}[0]{trace}{fetchdef};
    is($fetchdef->{bodySize}, length($sent), 'debug trace: the size of the body sent');
    ok(!exists $fetchdef->{body}, 'debug trace: no body in the fetch definition');
  }
}
else { note('feature "debug" not present in this SDK') }


# === audit ===

if (has_feature('audit')) {
  if (has_feature('netsim')) {
    my $sink = [];
    my $h = harness([
      fspec('netsim', 'failTimes' => 1, 'failStatus' => 500),
      fspec('audit', 'actor' => 'svc', 'sink' => sub { push @$sink, $_[0] }, 'max' => 5),
    ]);
    $h->op('opname' => 'remove', 'path' => '/w/1');
    $h->op('ctrl' => { 'actor' => 'per-call' });
    my $recs = $h->track('_audit')->{records};
    is(scalar @$recs, 2, 'audit one record per op');
    is($recs->[0]{outcome}, 'error', 'audit first outcome error');
    is($recs->[0]{actor}, 'svc', 'audit options actor');
    is($recs->[1]{actor}, 'per-call', 'audit per-call ctrl actor');
    is($recs->[1]{outcome}, 'ok', 'audit second outcome ok');
    is(scalar @$sink, 2, 'audit sink saw both records');
  }

  {
    my $h = harness([fspec('audit', 'now' => sub { 42 })]);
    $h->op;
    my $rec = $h->track('_audit')->{records}[0];
    is($rec->{actor}, 'anonymous', 'audit default actor');
    is($rec->{ts}, 42, 'audit injected clock');
  }

  for my $max (0, -1) {
    my $sink = [];
    my $h = harness([fspec('audit', 'max' => $max, 'sink' => sub { push @$sink, $_[0] })]);
    $h->op;
    $h->op('opname' => 'list');
    is_deeply([scalar @{ $h->track('_audit')->{records} }, scalar @$sink], [0, 2],
      "audit keeps nothing at a max of $max");
  }

  {
    my $h = harness([fspec('audit', 'max' => 2)]);
    $h->op;
    $h->op;
    $h->op;
    my $recs = $h->track('_audit')->{records};
    is(scalar @$recs, 2, 'audit bounds the record list');
    is_deeply([map { $_->{seq} } @$recs], [2, 3], 'audit keeps the newest records');
  }
}
else { note('feature "audit" not present in this SDK') }


# === file transfers: retry, metrics, audit, validate ===

# A body reader as the binary feature sends one: a coderef answering chunks.
sub body_reader {
  my ($text, $seen) = @_;
  my @left = ($text);
  return sub { my $c = shift @left; push @$seen, $c if defined $c && $seen; $c };
}

if (has_feature('retry')) {
  my $retry = fspec('retry', 'retries' => 3, 'minDelay' => 0, 'jitter' => 0, 'sleep' => sub { });

  {
    my $reopened = 0;
    my @sent;
    my ($server, $calls) = recording_server(sub {
      my ($n, $def) = @_;
      my $body = '';
      while (defined(my $c = $def->{body}->())) { $body .= $c }
      push @sent, [$body, $def->{body}];
      return ($n < 3 ? make_response(503) : make_response(200, { 'ok' => 1 }), undef);
    });
    my $h = harness([$retry], server => $server);
    my $res = $h->op('opname' => 'update', 'method' => 'PUT', 'body' => body_reader('abc'),
      'reopen' => sub { $reopened++; body_reader('abc') });
    ok($res->{ok}, 'D1: a stream with reopen is retried to success');
    is($reopened, 2, 'D1: reopen called for each further attempt');
    is_deeply([map { $_->[0] } @sent], ['abc', 'abc', 'abc'], 'D1: each attempt sent the whole body');
    my %distinct = map { (Scalar::Util::refaddr($_->[1]) => 1) } @sent;
    is(scalar keys %distinct, 3, 'D1: each attempt a different stream');
  }

  {
    my ($server, $calls) = recording_server(sub { (make_response(503), undef) });
    my $h = harness([$retry], server => $server);
    my $res = $h->op('opname' => 'update', 'method' => 'PUT', 'body' => body_reader('abc'));
    is(scalar @$calls, 1, 'D2: a stream without reopen is sent once');
    is($res->{error} && $res->{error}->code, 'binary_source_spent', 'D2: binary_source_spent');
    like("$res->{error}", qr/status 503.*cannot be sent again/, 'D2: message');
  }

  {
    my ($answer, $let) = held(503);
    my ($server) = recording_server(sub { ($answer, undef) });
    my $h = harness([$retry], server => $server);
    my $res = $h->op('opname' => 'update', 'method' => 'PUT', 'body' => body_reader('abc'));
    is($res->{error} && $res->{error}->code, 'binary_source_spent', 'D2: spent, with its answer in hand');
    is($let->{released}, 1, 'D2: an answer a spent stream is not sent again for is let go once: '
      . "the answer was let go $let->{released} time(s)");
  }

  {
    my ($server, $calls) = recording_server(sub { (make_response(503), undef) });
    my $h = harness([$retry], server => $server);
    my $res = $h->op('opname' => 'create', 'method' => 'POST', 'body' => body_reader('abc'),
      'reopen' => sub { body_reader('abc') });
    is(scalar @$calls, 1, 'D3: a POST stream is not retried');
    is($res->{result}{status}, 503, 'D3: the 503 returned');
  }

  {
    my ($server, $calls) = recording_server(sub {
      ($_[0] < 2 ? make_response(503) : make_response(200, { 'ok' => 1 }), undef);
    });
    my $h = harness([$retry], server => $server);
    my $res = $h->op('opname' => 'create', 'method' => 'POST', 'body' => body_reader('abc'),
      'reopen' => sub { body_reader('abc') }, 'headers' => { 'Idempotency-Key' => 'k1' });
    is(scalar @$calls, 2, 'D4: a keyed POST stream is retried');
    ok($res->{ok}, 'D4: 200');
  }

  {
    my ($server, $calls) = recording_server(sub {
      ($_[0] < 3 ? make_response(503) : make_response(200, { 'ok' => 1 }), undef);
    });
    my $h = harness([$retry], server => $server);
    my $res = $h->op('opname' => 'create', 'method' => 'POST', 'body' => 'abc');
    is(scalar @$calls, 3, 'D5: a POST of bytes keeps today\'s retry');
    ok($res->{ok}, 'D5: 200');
  }

  {
    my $half = 0;
    my ($server, $calls) = recording_server(sub {
      my $res = make_response(200, undef, { 'content-type' => 'audio/wav' });
      $res->{stream} = sub { die "the body broke after half\n" if $half++; 'half' };
      return ($res, undef);
    });
    my $h = harness([$retry], server => $server);
    my $res = $h->op('transfer' => 1, 'ctrl' => { 'transfer' => { 'direction' => 'read' } });
    is(scalar @$calls, 1, 'D6: a download answered 200 is not requested again');
    my $stream = $res->{ctx}{response}{stream};
    is($stream->(), 'half', 'D6: the body begins');
    ok(!eval { $stream->(); 1 }, 'D6: reading the body fails');
  }
}

if (has_feature('metrics') && has_feature('audit')) {
  my $h = harness([fspec('metrics'), fspec('audit')]);
  $h->op('ctrl' => { 'transfer' => { 'slot' => 'audio', 'direction' => 'read', 'count' => 5 } });
  $h->op('ctrl' => { 'transfer' => { 'slot' => 'audio', 'direction' => 'read', 'bytes' => 'abc' } });
  $h->op('opname' => 'update', 'body' => 'abcd',
    'ctrl' => { 'transfer' => { 'slot' => 'audio', 'direction' => 'write' } });
  $h->op('opname' => 'list');
  my $m = $h->track('_metrics');
  is_deeply($m->{total}{bytes}, { 'read' => 8, 'written' => 4 }, 'E1: total bytes');
  is_deeply($m->{ops}{'widget.load'}{bytes}, { 'read' => 8, 'written' => 0 }, 'E1: load bytes');
  ok(!exists $m->{ops}{'widget.list'}{bytes}, 'E1: a bucket that saw no transfer keeps its shape');
  my $recs = $h->track('_audit')->{records};
  is_deeply([map { [$_->{slot}, $_->{bytes}] } @$recs[0 .. 2]],
    [['audio', 5], ['audio', 3], ['audio', 4]], 'E1: audit slot and bytes');
  ok(!exists $recs->[3]{slot} && !exists $recs->[3]{bytes}, 'E1: a plain op has neither');
  unlike(Voxgig::Struct::jsonify([$m, $recs]), qr/abcd?"/, 'E1: nothing holds the bytes');
}

if (has_feature('validate')) {
  my $spec = { '`$OPEN`' => Voxgig::Struct::JTRUE(), 'title' => '`$STRING`', 'audio' => '`$STRING`' };
  my $source = ProjectNameSDK->binary->bytes('RIFF-CANARY', { type => 'audio/wav' });
  my $lift = ref(ProjectNameFeatures::make_feature('validate'))->can('_lifted_content');
  my $lifted = sub {
    my ($value) = @_;
    my $payload = { 'title' => 't' };
    my ($checked, $errs) = $lift->(
      { 'sources' => { 'audio' => $value } }, $spec, $payload);
    return ($checked, $errs, $payload);
  };
  {
    my ($checked, $errs, $payload) = $lifted->($source);
    is_deeply($errs, [], 'F1: a source is file content');
    is($checked->{audio}, '`$ANY`', 'F1: the field is checked as any');
    unlike(Voxgig::Struct::jsonify($payload), qr/RIFF-CANARY/, 'F5: the payload holds the description');
  }
  {
    my (undef, $errs) = $lifted->([$source, "\x00\x01", 'text']);
    is_deeply($errs, [], 'F2: a list of content');
  }
  {
    my (undef, $errs) = $lifted->(7);
    like(join(';', @$errs), qr/audio to be file content/, 'F3: a number is not content');
  }
  {
    my ($checked, $errs) = $lift->({ 'sources' => {} }, $spec, {});
    is($checked->{audio}, '`$STRING`', 'F4: nothing lifted keeps the spec');
  }
  for my $mode ('throw', 'report') {
    for my $case (['t', 1], [5, 2]) {
      my ($title, $count) = @$case;
      my @seen;
      my $h = harness([{ name => 'validate',
        options => { mode => $mode, onInvalid => sub { push @seen, $_[0] } } }]);
      my $f = $h->feature('validate');
      $f->{spec} = { 'episode' => { 'op' => { 'create' => $spec } } };
      my $ctx = $h->{utility}{make_context}->({ 'opname' => 'create',
        'entity' => HarnessFakeEntity->new('episode'),
        'reqdata' => { 'title' => $title, 'password' => 'hunter22' } }, $h->{rootctx});
      $ctx->{sources} = { 'audio' => 7 };
      $f->PreSpec($ctx);
      is(defined $ctx->{out}{spec} ? 'throw' : 'report', $mode, "F6: $mode decides the call");
      is_deeply([map { scalar @{ $_->{errs} } } @seen], [$count], "F6: $mode tells the callback once");
      like($seen[0]{errs}[0], qr/audio to be file content/, "F6: $mode names the file");
      is($seen[0]{data}{password}, '[redacted]', "F6: $mode masks the record");
    }
  }

  my $h = harness([{ name => 'validate', options => {} }]);
  my $f = $h->feature('validate');
  $f->{spec} = { 'episode' => {
    'op' => { 'create' => { '`$OPEN`' => Voxgig::Struct::JTRUE(), 'title' => '`$STRING`' } },
    'action' => { 'create' => { 'publish' => { 'title' => '`$ANY`', 'shelf' => '`$STRING`' } } } } };
  for my $case (['publish', 'shelf'], ['publish', 'title', 'shelf'], ['', 'shelf', 'title'], ['copy', 'title']) {
    my ($action, $given, $lacks) = @$case;
    my $ctx = $h->{utility}{make_context}->({ 'opname' => 'create',
      'entity' => HarnessFakeEntity->new('episode'), 'reqdata' => { $given => 'a' },
      'point' => { $action ? ('select' => { '$action' => $action }) : () } }, $h->{rootctx});
    $f->PreSpec($ctx);
    my $err = $ctx->{out}{spec};
    my $said = defined $err ? $err->{msg} : '';
    like($said, defined $lacks ? qr/field $lacks/ : qr/^$/,
      "validate holds an action to what its own route takes: '$action' given $given");
  }
}


# === action keys ===
# A custom action is "$action" in the request argument, and its keys name
# it: "<entity>.<op>:<action>", most specific first.

{
  my $AUDIO = { '$action' => 'audio', 'id' => 'e1' };
  my $RECORD = { 'id' => 'e1' };
  my $RULES = { 'episode.load' => 'read', 'episode.load:audio' => 'audio' };

  if (has_feature('rbac')) {
    {
      my ($server, $calls) = recording_server();
      my $h = harness([fspec('rbac', 'rules' => $RULES, 'permissions' => ['read'])],
        server => $server);
      ok($h->op('entity' => 'episode', 'reqmatch' => $RECORD)->{ok},
        'action-keys rbac: the record is granted');
      my $res = $h->op('entity' => 'episode', 'reqmatch' => $AUDIO);
      is($res->{error}{code}, 'rbac_denied', 'action-keys rbac: the action is refused');
      like($res->{error}{msg}, qr/operation "load:audio"/, 'action-keys rbac: the refusal names the action');
      is(scalar @$calls, 1, 'action-keys rbac: the refused action sends nothing');
      is($h->track('_rbac')->{last}{action}, 'audio', 'action-keys rbac: last names the action');
    }

    {
      my $h = harness([fspec('rbac', 'rules' => $RULES, 'permissions' => ['audio'])]);
      is($h->op('entity' => 'episode', 'reqmatch' => $RECORD)->{error}{code}, 'rbac_denied',
        'action-keys rbac: the record is refused');
      ok(!exists $h->track('_rbac')->{last}{action}, 'action-keys rbac: a plain last has no action');
      ok($h->op('entity' => 'episode', 'reqmatch' => $AUDIO)->{ok},
        'action-keys rbac: the action is granted');
    }

    {
      my $h = harness([fspec('rbac', 'rules' => { 'episode.load' => 'read' }, 'permissions' => [])]);
      is($h->op('entity' => 'episode', 'reqmatch' => $AUDIO)->{error}{code}, 'rbac_denied',
        'action-keys rbac: with no action rule an action falls back to its operation');
    }

    {
      my $h = harness([fspec('rbac', 'rules' => { 'episode.create:upload' => 'write' }, 'permissions' => [])]);
      my $upload = { '$action' => 'upload' };
      is($h->op('opname' => 'create', 'entity' => 'episode', 'reqdata' => $upload)->{error}{code},
        'rbac_denied', 'action-keys rbac: a data op reads its action from reqdata');
      ok($h->op('opname' => 'create', 'entity' => 'episode', 'reqmatch' => $upload)->{ok},
        'action-keys rbac: a data op ignores reqmatch');
    }
  }

  if (has_feature('metrics')) {
    my $h = harness([fspec('metrics')]);
    $h->op('entity' => 'episode', 'reqmatch' => $RECORD);
    $h->op('entity' => 'episode', 'reqmatch' => $AUDIO);
    $h->op('entity' => 'episode', 'reqmatch' => $AUDIO);
    my $m = $h->track('_metrics');
    is($m->{total}{count}, 3, 'action-keys metrics: total counts both');
    is($m->{ops}{'episode.load'}{count}, 1, 'action-keys metrics: the operation');
    is($m->{ops}{'episode.load:audio'}{count}, 2, 'action-keys metrics: the action apart');
  }

  if (has_feature('audit')) {
    my $h = harness([fspec('audit')]);
    $h->op('entity' => 'episode', 'reqmatch' => $RECORD);
    $h->op('entity' => 'episode', 'reqmatch' => $AUDIO);
    my $recs = $h->track('_audit')->{records};
    ok(!exists $recs->[0]{action}, 'action-keys audit: a plain record has no action');
    is($recs->[0]{op}, 'load', 'action-keys audit: plain op');
    is($recs->[1]{action}, 'audio', 'action-keys audit: a record names its action');
    is($recs->[1]{op}, 'load', 'action-keys audit: action op');
  }

  if (has_feature('cost')) {
    {
      my $sink = [];
      my $h = harness([fspec('cost',
        'rates' => { 'episode.load' => 1, 'episode.load:audio' => 5 },
        'sink' => sub { push @$sink, $_[0] })]);
      $h->op('entity' => 'episode', 'reqmatch' => $RECORD);
      $h->op('entity' => 'episode', 'reqmatch' => $AUDIO);
      my $cost = $h->track('_cost');
      is($cost->{total}{amount}, 6, 'action-keys cost: total');
      is_deeply($cost->{ops}{'episode.load'}, { 'calls' => 1, 'amount' => 1 },
        'action-keys cost: the operation');
      is_deeply($cost->{ops}{'episode.load:audio'}, { 'calls' => 1, 'amount' => 5 },
        'action-keys cost: the action apart');
      ok(!exists $sink->[0]{action}, 'action-keys cost: a plain record has no action');
      is($sink->[1]{action}, 'audio', 'action-keys cost: a record names its action');
      is($cost->{last}{action}, 'audio', 'action-keys cost: last names the action');
    }

    {
      my $h = harness([fspec('cost', 'rates' => { 'episode.load' => 2, '*' => 9 })]);
      $h->op('entity' => 'episode', 'reqmatch' => $AUDIO);
      is_deeply($h->track('_cost')->{ops}{'episode.load:audio'}, { 'calls' => 1, 'amount' => 2 },
        'action-keys cost: an action with no rate of its own takes its operation\'s');
    }
  }

  # An action is the caller's own string, so what a consumer reads of it is
  # cleaned; the rule or rate it names still matches the raw action.
  my $SECRET = 'CANARY-ACTION-k9x2m7q4p1';
  my $SECRET_REQ = { '$action' => $SECRET, 'id' => 'e1' };

  if (has_feature('rbac')) {
    my $h = harness([fspec('rbac', 'rules' => { "episode.load:$SECRET" => 'never' }, 'permissions' => [])]);
    $h->register_secret($SECRET);
    is($h->op('entity' => 'episode', 'reqmatch' => $SECRET_REQ)->{error}{code}, 'rbac_denied',
      'action-keys rbac: a rule keyed on a secret action still decides');
    my $last = $h->track('_rbac')->{last};
    is($last->{action}, '[redacted]', 'action-keys rbac: a secret action is cleaned in its record');
    ok(!grep({ defined $_ && !ref $_ && index($_, $SECRET) >= 0 } values %$last),
      'action-keys rbac: the record holds no secret');
  }

  if (has_feature('metrics')) {
    {
      my $h = harness([fspec('metrics')]);
      $h->register_secret($SECRET);
      $h->op('entity' => 'episode', 'reqmatch' => $SECRET_REQ);
      $h->op('entity' => 'episode', 'reqmatch' => $AUDIO);
      my $ops = $h->track('_metrics')->{ops};
      ok(!grep({ index($_, $SECRET) >= 0 } keys %$ops),
        'action-keys metrics: no bucket name holds a secret action: ' . join(', ', sort keys %$ops));
      is($ops->{'episode.load:[redacted]'}{count}, 1, 'action-keys metrics: the secret action is filed cleaned');
      is($ops->{'episode.load:audio'}{count}, 1, 'action-keys metrics: a plain action is filed as before');
    }

    {
      my $h = harness([fspec('metrics')]);
      $h->register_secret($SECRET)->{active} = 0;
      $h->op('entity' => 'episode', 'reqmatch' => $SECRET_REQ);
      is($h->track('_metrics')->{ops}{"episode.load:$SECRET"}{count}, 1,
        'action-keys metrics: with clean off the action stays raw');
    }
  }

  if (has_feature('rbac') && has_feature('metrics') && has_feature('cost')) {
    my $h = harness([
      fspec('rbac', 'rules' => { 'episode.load:audio' => 'read' }, 'permissions' => ['read']),
      fspec('metrics'),
      fspec('cost', 'rates' => { 'episode.load:audio' => 3 }),
    ]);
    push @{ $h->clean_config->{keys} }, 'action';
    ok($h->op('entity' => 'episode', 'reqmatch' => $AUDIO)->{ok},
      'action-keys: a sensitive action key leaves the rule matching');
    is($h->track('_rbac')->{last}{action}, '[redacted]', 'action-keys rbac: a sensitive action key masks the record');
    is_deeply([keys %{ $h->track('_metrics')->{ops} }], ['episode.load:[redacted]'],
      'action-keys metrics: a sensitive action key masks the bucket name');
    is_deeply($h->track('_cost')->{ops}, { 'episode.load:[redacted]' => { 'calls' => 1, 'amount' => 3 } },
      'action-keys cost: a sensitive action key masks the bucket name');
  }

  if (has_feature('cost')) {
    my $h = harness([fspec('cost', 'rates' => { "episode.load:$SECRET" => 5, 'episode.load' => 1 })]);
    $h->register_secret($SECRET);
    $h->op('entity' => 'episode', 'reqmatch' => $SECRET_REQ);
    $h->op('entity' => 'episode', 'reqmatch' => $AUDIO);
    my $ops = $h->track('_cost')->{ops};
    ok(!grep({ index($_, $SECRET) >= 0 } keys %$ops),
      'action-keys cost: no bucket name holds a secret action: ' . join(', ', sort keys %$ops));
    is_deeply($ops->{'episode.load:[redacted]'}, { 'calls' => 1, 'amount' => 5 },
      'action-keys cost: a rate keyed on a secret action still prices it, filed cleaned');
    is_deeply($ops->{'episode.load:audio'}, { 'calls' => 1, 'amount' => 1 },
      'action-keys cost: a plain action is filed as before');
  }
}


# === per-call state ===

{
  my @names = grep { has_feature($_) } qw(audit debug telemetry metrics cost);
  if (has_feature('netsim') && @names) {
    my $h = harness([fspec('netsim', 'failEvery' => 2, 'failStatus' => 500),
      map { fspec($_) } @names]);
    $h->op('path' => "/w/$_") for 1 .. 20;
    for my $name (@names) {
      my $f = $h->feature($name);
      for my $table (qw(seen entries spans starts pending)) {
        next unless ref($f->{$table}) eq 'HASH';
        is(scalar(keys %{ $f->{$table} }), 0,
          "$name $table holds no call after 20 calls");
      }
    }
    is(scalar @{ $h->track('_audit')->{records} }, 20, 'audit records every one of 20 calls')
      if grep { 'audit' eq $_ } @names;
  }
}

# === one call, one id ===

if (has_feature('telemetry') && has_feature('debug') && has_feature('audit')) {
  my $h = harness([fspec('telemetry'), fspec('debug'), fspec('audit')]);
  $h->op;
  $h->op('opname' => 'list');
  my $ids = sub { [map { $_->{correlationId} } @{ $_[0] }] };
  my $calls = $ids->($h->track('_audit')->{records});
  is(scalar @$calls, 2, 'telemetry, debug and audit: two calls audited');
  is(scalar(grep { defined $_ && !ref $_ && '' ne $_ } @$calls), 2,
    'telemetry, debug and audit: each call id is a non-empty string');
  isnt($calls->[0], $calls->[1], 'telemetry, debug and audit: each call has its own id');
  is_deeply($ids->($h->track('_telemetry')->{spans}), $calls,
    'telemetry, debug and audit: spans carry the call ids');
  is_deeply($ids->($h->track('_debug')->{entries}), $calls,
    'telemetry, debug and audit: debug entries carry the call ids');
}
else { note('feature "telemetry", "debug" or "audit" not present in this SDK') }


# === clienttrack ===

if (has_feature('clienttrack')) {
  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('clienttrack',
      'clientName' => 'Acme', 'clientVersion' => '2.0.0')], server => $server);
    $h->ready;
    $h->op;
    $h->op;
    my $h0 = $calls->[0]{fetchdef}{headers};
    my $h1 = $calls->[1]{fetchdef}{headers};
    is($h0->{'User-Agent'}, 'Acme/2.0.0', 'clienttrack UA');
    is($h0->{'X-Client-Id'}, $h1->{'X-Client-Id'}, 'clienttrack stable client id');
    isnt($h0->{'X-Request-Id'}, $h1->{'X-Request-Id'}, 'clienttrack unique request ids');
    is($h->track('_clienttrack')->{requests}, 2, 'clienttrack tracked 2 requests');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('clienttrack')], server => $server);
    $h->ready;
    $h->op('headers' => { 'User-Agent' => 'mine' });
    is($calls->[0]{fetchdef}{headers}{'User-Agent'}, 'mine',
      'clienttrack does not clobber a caller user-agent');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('clienttrack',
      'sessionId' => 'S1', 'idgen' => sub { "$_[0]-1" })], server => $server);
    $h->ready;
    $h->op;
    is($calls->[0]{fetchdef}{headers}{'X-Client-Id'}, 'S1', 'clienttrack fixed session');
    is($calls->[0]{fetchdef}{headers}{'X-Request-Id'}, 'request-1',
      'clienttrack injected idgen');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('clienttrack')], server => $server);
    # no ready() -> PreRequest lazily creates the session id
    $h->op;
    ok(defined $calls->[0]{fetchdef}{headers}{'X-Client-Id'},
      'clienttrack lazily creates the session id');
  }
}
else { note('feature "clienttrack" not present in this SDK') }


# === paging ===

# What the config says of a list's paging, the answer the list gets, the
# requests it sends and the record it leaves. One with `answers` gets them in
# turn, and its record is that of the last one.
my $PAGING_CASES = <<'JSON';
[
  {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": "c2"}},
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
  {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": ""}},
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
    "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
    "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
    "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
  {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
    "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a more flag that wins over a cursor",
    "page": {"cursor": "body.page.end", "more": "body.page.more"},
    "res": {"has_more": true, "page": {"end": "c9", "more": false}},
    "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
  {"name": "a total", "page": {"total": "body.meta.count"},
    "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
  {"name": "a total the header states", "page": {"total": "body.meta.count"},
    "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
  {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
    "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
    "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
  {"name": "a route that takes a cursor", "query": ["cursor"],
    "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
  {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
    "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
  {"name": "a blank cursor",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a blank header",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
    "urls": ["/w", "/w?page=2"],
    "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
  {"name": "a cursor of 0", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
    "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a next page of 0",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "0"}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a next page of false",
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "more pages by their number", "query": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
      {"res": {"has_more": false}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "more pages by their number in the body", "fields": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "more pages and nothing to ask with",
    "answers": [{"res": {"has_more": true}}],
    "urls": ["/w"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
  {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
    "answers": [{"res": {"next": "/w?page=1"}}],
    "urls": ["/w?limit=5&page=1"],
    "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
  {"name": "the page number just asked for", "query": ["page"],
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
  {"name": "a cursor that comes back",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
  {"name": "a scroll until a page is empty", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
      {"res": [2], "headers": {"x-cursor": "s1"}},
      {"res": [], "headers": {"x-cursor": "s1"}}],
    "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "an empty page with a new cursor", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link beside the cursor just asked for", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": "c2"}},
      {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
    "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
    "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
    "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
  {"name": "a cursor beside an empty next cursor",
    "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link to another origin",
    "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
    "urls": ["/w"],
    "paging": {"next": null, "foreign": "https://other.test/w?page=2",
      "hasMore": false, "unreachable": true}},
  {"name": "a URL for the next page",
    "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a path for the next page",
    "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
    "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number where a next is a link", "options": {"next": "url"},
    "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a next that is a page number", "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
    "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link inside a next",
    "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
      {"res": {"next": {"page": 4}}}],
    "urls": ["/w", "/w?after=2", "/w?after=3"],
    "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
    "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a next that is a flag", "query": ["page"],
    "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
    "answers": [{"res": {"meta": {"after": true}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the query", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": {"id": 5}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
    "body": {"about": "x"},
    "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
      {"res": {"next_cursor": {}}}],
    "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
    "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
  {"name": "a page count", "query": ["page"],
    "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
    "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
    "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
      {"res": {"pages": [3], "limit": 2, "total": 4}}],
    "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
  {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
    "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
      {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
    "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size of 0", "query": ["page"],
    "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next link whose URL holds a comma", "query": ["page"],
    "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
    "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next page given as an object", "query": ["page"],
    "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
      {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
    "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
    "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
    "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a link that is not next", "query": ["page"],
    "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside an empty header", "query": ["page"],
    "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a next of null", "query": ["page"],
    "answers": [{"res": {"totalPages": 3, "next": null}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
    "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count on a route that takes no page",
    "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
      {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
    "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
      {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a cursor under the name the model records", "query": ["marker"],
    "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
    "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
    "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
    "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
    "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
    "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
    "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets over the one the model records", "query": ["page"],
    "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
    "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
    "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
    "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
    "answers": [{"res": {"next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
    "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
      {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
    "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
    "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
  {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
    "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
]
JSON

# A point as the generated config writes it.
sub paging_point {
  my ($case) = @_;
  return { 'kind' => 'graphql', 'method' => 'POST', 'graphql' => {
    'vars' => [ map { +{ 'name' => $_ } } @{ $case->{vars} } ],
    'page' => { 'connpath' => 'data.w', 'cursor' => 'pageInfo.endCursor', 'more' => 'pageInfo.hasNextPage' },
  } } if $case->{vars};
  my $page = { %{ $case->{page} || {} } };
  for my $held (values %$page) {
    $held = "`$held`" if Voxgig::Struct::T_string() & Voxgig::Struct::typify($held);
  }
  my $point = {
    'kind' => 'http', 'method' => 'GET',
    'args' => { 'query' => [ map { +{ 'name' => $_, 'orig' => $_, 'kind' => 'query' } } @{ $case->{query} || [] } ] },
    'transform' => {
      'res' => '`body.items`',
      %$page ? ('page' => $page) : (),
    },
  };
  return $case->{fields} ? { %$point, 'method' => 'POST', 'fields' => $case->{fields} } : $point;
}

if (has_feature('paging')) {
  for my $case (@{ Voxgig::Struct::parse_json($PAGING_CASES) }) {
    my @answers = @{ $case->{answers} || [$case] };
    my ($server, $calls) = recording_server(sub {
      my ($n) = @_;
      my $answer = $answers[$n < @answers ? $n - 1 : -1];
      (make_response(200, $answer->{res}, $answer->{headers} || {}), undef);
    });
    my $h = harness([fspec('paging', %{ $case->{options} || {} })], server => $server);
    my $pg = {};
    for my $n (0 .. $#{ $case->{urls} }) {
      my $point = paging_point($case);
      $h->op('opname' => 'list', 'method' => $point->{method}, 'path' => '/w', 'point' => $point,
        'body' => $case->{body} && { %{ $case->{body} } }, 'ctrl' => { 'paging' => $pg });
      is($calls->[$n]{url}, 'http://api.test' . $case->{urls}[$n], "paging, $case->{name}: request $n");
      is_deeply(Voxgig::Struct::parse_json($calls->[$n]{fetchdef}{body}), $case->{bodies}[$n],
        "paging, $case->{name}: body $n") if $case->{bodies};
      ok($pg->{hasMore}, "paging, $case->{name}: more after request $n") if $n < $#answers;
      next if $n != $#answers;
      for my $part (sort keys %{ $case->{paging} }) {
        my $want = $case->{paging}{$part};
        $want = Voxgig::Struct::is_jbool($want) ? ProjectNameHelpers::is_true($want) : undef if ref $want;
        is($pg->{$part}, $want, "paging, $case->{name}: $part");
      }
    }
  }

  {
    my ($server, $calls) = recording_server(sub {
      (make_response(200, { 'items' => [1, 2] }, {
        'x-next-page' => '2', 'x-total-count' => '5',
        'link' => '</w?page=2>; rel="next"',
      }), undef);
    });
    my $h = harness([fspec('paging', 'limit' => 2)], server => $server);
    my $res = $h->op('opname' => 'list', 'path' => '/w', 'point' => paging_point({ 'query' => ['page'] }));
    like($calls->[0]{url}, qr/[?&]page=1(&|$)/, 'paging stamps page');
    like($calls->[0]{url}, qr/[?&]limit=2(&|$)/, 'paging stamps limit');
    my $paging = $res->{result}{paging};
    is($paging->{nextPage}, 2, 'paging nextPage');
    is($paging->{totalCount}, 5, 'paging totalCount');
    is($paging->{next}, '/w?page=2', 'paging link next');
    ok($paging->{hasMore}, 'paging hasMore');
  }

  {
    my ($server, $calls) = recording_server(sub {
      (make_response(200, { 'nextCursor' => 'abc', 'hasMore' => Voxgig::Struct::JTRUE() }), undef);
    });
    my $h = harness([fspec('paging')], server => $server);
    my $res = $h->op('opname' => 'list', 'path' => '/w',
      'ctrl' => { 'paging' => { 'cursor' => 'xyz' } });
    like($calls->[0]{url}, qr/[?&]cursor=xyz(&|$)/, 'paging explicit cursor request');
    is($res->{result}{paging}{cursor}, 'abc', 'paging body cursor');
    ok($res->{result}{paging}{hasMore}, 'paging body hasMore');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('paging')], server => $server);
    my $res = $h->op('path' => '/w/1', 'point' => paging_point({ 'query' => ['page'] }));
    unlike($calls->[0]{url}, qr/[?&]page=/, 'paging non-list op not paged (url)');
    ok(!defined $res->{result}{paging}, 'paging non-list op not paged (result)');
  }

  subtest 'paging follows a link to a server the operation declares' => sub {
    my $point = { 'servers' => [{ 'url' => 'https://files.api.test/v1' }] };
    my $link = 'https://files.api.test/v1/widget?after=b3';
    my ($server, $calls) = recording_server(sub {
      my ($n) = @_;
      (make_response(200, [$n], 1 == $n ? { 'link' => "<$link>; rel=\"next\"" } : {}), undef);
    });
    my $h = harness([fspec('paging')], server => $server);
    my $pg = {};
    $h->op('opname' => 'list', 'path' => '/widget', 'ctrl' => { 'paging' => $pg }, 'point' => $point);
    ok(!defined $pg->{foreign}, 'the link is not foreign');
    ok($pg->{hasMore}, 'more after the first page');
    $h->op('opname' => 'list', 'path' => '/widget', 'ctrl' => { 'paging' => $pg }, 'point' => $point);
    is_deeply([map { $_->{url} } @$calls], ['http://api.test/widget', $link],
      'the second page is asked of the declared server');
    ok(!$pg->{hasMore}, 'no more after the second page');

    my ($other) = recording_server(sub {
      (make_response(200, [1], { 'link' => "<$link>; rel=\"next\"" }), undef);
    });
    my $without = harness([fspec('paging')], server => $other);
    $pg = {};
    $without->op('opname' => 'list', 'path' => '/widget', 'ctrl' => { 'paging' => $pg });
    is($pg->{foreign}, $link, 'without the server the link is foreign');
    ok(!$pg->{hasMore}, 'and the walk ends');
  };

  subtest 'paging keeps a path from a declared server it followed on that server' => sub {
    my $point = { 'servers' => [{ 'url' => 'https://files.api.test/v1' }] };
    my @links = ('<https://files.api.test/v1/widget?after=b3>; rel="next"', '</v1/widget?after=c4>; rel="next"');
    my ($server, $calls) = recording_server(sub {
      my ($n) = @_;
      (make_response(200, [$n], defined $links[$n - 1] ? { 'link' => $links[$n - 1] } : {}), undef);
    });
    my $h = harness([fspec('paging')], server => $server);
    my $pg = {};
    $h->op('opname' => 'list', 'path' => '/widget', 'ctrl' => { 'paging' => $pg }, 'point' => $point);
    $h->op('opname' => 'list', 'path' => '/widget', 'ctrl' => { 'paging' => $pg }, 'point' => $point);
    is($pg->{next}, 'https://files.api.test/v1/widget?after=c4', 'the relative link stays on the server');
    $h->op('opname' => 'list', 'path' => '/widget', 'ctrl' => { 'paging' => $pg }, 'point' => $point);
    is_deeply([map { $_->{url} } @$calls], ['http://api.test/widget',
      'https://files.api.test/v1/widget?after=b3', 'https://files.api.test/v1/widget?after=c4'],
      'every page after the first is asked of the server');
    ok(!$pg->{hasMore}, 'no more after the third page');
  };
}
else { note('feature "paging" not present in this SDK') }


# === streaming ===

if (has_feature('streaming')) {
  {
    my $clock = HarnessClock->new;
    my ($server, $calls) = recording_server(sub {
      (make_response(200, ['a', 'b', 'c']), undef);
    });
    my $h = harness([fspec('streaming',
      'chunkDelay' => 5, 'sleep' => $clock->sleeper)], server => $server);
    my $res = $h->op('opname' => 'list', 'path' => '/w');
    ok($res->{result}{streaming}, 'streaming flag set');
    my $seen = drain_stream($res->{result}{stream});
    is_deeply($seen, ['a', 'b', 'c'], 'streaming streams list items');
    is($clock->time, 15, 'streaming chunkDelay per item');
    is($h->track('_streaming')->{opened}, 1, 'streaming tracked 1 open');
  }

  {
    my ($server, $calls) = recording_server(sub {
      (make_response(200, [1, 2, 3, 4, 5]), undef);
    });
    my $h = harness([fspec('streaming', 'chunkSize' => 2)], server => $server);
    my $res = $h->op('opname' => 'list', 'path' => '/w');
    is_deeply(drain_stream($res->{result}{stream}), [[1, 2], [3, 4], [5]],
      'streaming batches with chunkSize');
  }

  {
    my ($server, $calls) = recording_server(sub { (make_response(200, [1, 2]), undef) });
    my $h = harness([fspec('streaming')], server => $server);
    my $kept = $h->op('opname' => 'list', 'path' => '/w')->{result};
    ok($kept->{streaming}, 'streaming: a result to let go is streamed');
    Scalar::Util::weaken($kept);
    ok(!defined $kept, 'streaming: a result the caller lets go is freed');
  }

  {
    my $h = harness([fspec('streaming')]);
    my $res = $h->op;
    ok(!defined $res->{result}{streaming}, 'streaming non-list op is not streamed');
  }
}
else { note('feature "streaming" not present in this SDK') }


# === proxy ===

if (has_feature('proxy')) {
  {
    my ($server, $calls) = recording_server();
    my $agent_url;
    my $h = harness([fspec('proxy',
      'url' => 'http://proxy:8080',
      'agent' => sub { $agent_url = $_[0]; return { 'a' => 1 } })], server => $server);
    $h->op;
    is($calls->[0]{fetchdef}{proxy}, 'http://proxy:8080', 'proxy routes');
    is_deeply($calls->[0]{fetchdef}{dispatcher}, { 'a' => 1 }, 'proxy agent factory used');
    is($agent_url, 'http://proxy:8080', 'proxy agent factory got proxy url');
    is($h->track('_proxy')->{routed}, 1, 'proxy tracked 1 routed');
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('proxy',
      'url' => 'http://proxy:8080', 'noProxy' => ['api.test'])],
      server => $server, base => 'http://api.test');
    $h->op;
    ok(!defined $calls->[0]{fetchdef}{proxy}, 'proxy bypasses noProxy hosts');
  }

  {
    local $ENV{HTTPS_PROXY} = 'http://env-proxy:8080';
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('proxy', 'fromEnv' => 1)], server => $server);
    $h->op;
    is($calls->[0]{fetchdef}{proxy}, 'http://env-proxy:8080',
      'proxy fromEnv reads HTTPS_PROXY');
  }

  for my $case ([[], undef], [['other.test'], 'http://env-proxy:8080']) {
    my ($no_proxy, $expected) = @$case;
    local $ENV{HTTPS_PROXY} = 'http://env-proxy:8080';
    local $ENV{NO_PROXY} = 'api.test';
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('proxy', 'fromEnv' => 1, 'url' => '', 'noProxy' => $no_proxy)],
      server => $server, base => 'http://api.test');
    $h->op;
    is($calls->[0]{fetchdef}{proxy}, $expected,
      "proxy fromEnv fills an empty option, noProxy [@$no_proxy]");
  }

  {
    my ($server, $calls) = recording_server();
    my $h = harness([fspec('proxy', 'active' => 0)], server => $server);
    $h->op;
    ok(!defined $calls->[0]{fetchdef}{proxy}, 'proxy inactive is a no-op');

    my ($server2, $calls2) = recording_server();
    local %ENV = %ENV;
    delete @ENV{qw(HTTPS_PROXY https_proxy HTTP_PROXY http_proxy)};
    my $h2 = harness([fspec('proxy')], server => $server2);
    $h2->op;
    ok(!defined $calls2->[0]{fetchdef}{proxy}, 'proxy without url is a no-op');

    my ($server3, $calls3) = recording_server();
    my $h3 = harness([fspec('proxy', 'url' => '', 'noProxy' => [])], server => $server3);
    $h3->op;
    ok(!defined $calls3->[0]{fetchdef}{proxy}, 'proxy with an empty url is a no-op');
  }
}
else { note('feature "proxy" not present in this SDK') }


# === composition ===

if (has_feature('cache') && has_feature('netsim')) {
  my $h = harness([
    fspec('netsim', 'failEvery' => 2),
    fspec('cache', 'ttl' => 10000),
  ]);
  ok($h->op('path' => '/w')->{ok}, 'cache+netsim first call ok');
  ok($h->op('path' => '/w')->{ok}, 'cache+netsim hit skips the simulated failure');
  is($h->track('_netsim')->{calls}, 1, 'cache+netsim only 1 transport call');
}

done_testing();
