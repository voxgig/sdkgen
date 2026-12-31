#!perl
# ProjectName SDK primary utility test
#
# Corpus sections run through the vendored omni runner, via the resolver
# in t/omni.pm (struct-runner shape over native Voxgig::Omni). The inline
# corpus engine this file used to carry is retired: omni resolves
# arguments, applies the null rules, and enforces out/err/match - the
# subjects below only adapt each utility's calling convention.
#
# Three conventions to know when adding a section:
#
# - Subjects receive the contextified entry as a map-face VIEW; unwrap the
#   live blessed context with ProjectNameOmni::livectx before calling a
#   utility (utilities call methods on it - `$ctx->make_error`).
#
# - Utilities that answer as a (value, err) PAIR go through _unwrap, which
#   dies with the err so omni can match it against `err:` expectations.
#   Utilities that answer bare values (or die) are passed straight in.
#
# - `match: {ctx: ...}` assertions read the LIVE context after the subject
#   ran - the resolver's view presents the context object as the map omni
#   walks, camelCase keys included.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Scalar::Util ();
use File::Basename ();
use Cwd ();

use ProjectNameSDK;

require(Cwd::abs_path("$FindBin::Bin/omni.pm"));
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

my $TEST_JSON = Cwd::abs_path("$FindBin::Bin/../SDKREL/.sdk/test/test.json");

unless (defined $TEST_JSON && -e $TEST_JSON) {
  plan skip_all => 'test.json corpus not found';
}

my $_runner = ProjectNameOmni::make_runner($TEST_JSON, ProjectNameSDK->test(undef, undef));
my $_run = $_runner->('primary');

my $spec = $_run->{spec};
my $runset = $_run->{runset};
my $runsetflags = $_run->{runsetflags};
translated_corpus($spec);

# Under the old inline runner the suite drove the SDK directly; under omni
# the runpack's client is the provider wrapping it. This suite treats the
# client as the SDK - so unwrap the real instance (mirrors ts/py).
my $client = $_run->{client}{sdk};
my $utility = $client->get_utility;

ok(Voxgig::Struct::ismap($spec), 'primary section found in test.json');


# Sections deliberately left empty in the shared corpus
# (.sdk/test/primary/<name>.aontu carries a PENDING header). Everything else
# MUST contribute cases.
my %PENDING = map { $_ => 1 } qw(
  fetcher makeFetchDef makeResult featureAdd featureHook featureInit
);


# === Helper packages ===

{
  package TestHookFeature;
  our @ISA = ('ProjectNameBaseFeature');

  sub new {
    my ($class, $fn) = @_;
    my $self = ProjectNameBaseFeature::new($class);
    $self->{hook_fn} = $fn;
    return $self;
  }

  sub TestHook {
    my ($self) = @_;
    $self->{hook_fn}->() if $self->{hook_fn};
    return;
  }
}

{
  package TestInitFeature;
  our @ISA = ('ProjectNameBaseFeature');

  sub new {
    my ($class, $name, $active, $fn) = @_;
    my $self = ProjectNameBaseFeature::new($class);
    $self->{name} = $name;
    $self->{active} = $active;
    $self->{init_fn} = $fn;
    return $self;
  }

  sub init {
    my ($self) = @_;
    $self->{init_fn}->() if $self->{init_fn};
    return;
  }
}


# === Helpers ===

# What a case that gives no option expects: this SDK's own defaults, which
# its project may set.
sub defaults {
  my ($out, $spec) = @_;
  return { map { $_ => ref($out->{$_}) ? defaults($out->{$_}, $spec->{$_}) : $spec->{$_} } keys %$out };
}

# The options a case gives, by id or by an earlier path, where this SDK sets
# them (D36), with what make_options returns; an error naming an option by an
# earlier name names it by today's.
sub translated_corpus {
  my ($corpus) = @_;
  return unless ref($corpus) eq 'HASH';
  for my $name (sort keys %$corpus) {
    my $section = $corpus->{$name};
    next unless ref($section) eq 'HASH';
    my $setup = ref($section->{DEF}) eq 'HASH' ? $section->{DEF}{setup} : undef;
    if (ref($setup) eq 'HASH') {
      $setup->{$_} = ProjectNameTestRunner::translated($setup->{$_}) for sort keys %$setup;
    }
    for my $group (values %$section) {
      next unless ref($group) eq 'HASH' && ref($group->{set}) eq 'ARRAY';
      for my $kase (grep { ref($_) eq 'HASH' } @{ $group->{set} }) {
        my $in = $kase->{in};
        # Read by value: a foreach alias would create the keys a case lacks.
        my @holders = grep { ref($_) eq 'HASH' }
          map { $_->[0] } [$kase->{ctx}], [$in], [ref($in) eq 'HASH' ? $in->{config} : undef];
        for my $holder (@holders) {
          $holder->{options} = ProjectNameTestRunner::translated($holder->{options})
            if ref($holder->{options}) eq 'HASH';
        }
        if ('makeOptions' eq $name && ref($kase->{match}) eq 'HASH' && defined $kase->{match}{out}) {
          my $out = ProjectNameTestRunner::translated($kase->{match}{out});
          my $given = grep { ref($_) && %$_ } $in->{options}, ($in->{config} || {})->{options};
          $kase->{match}{out} = $given ? $out : defaults($out, ProjectNameSchema::optspec());
        }
        $kase->{err} = ProjectNameTestRunner::renamed_text($kase->{err})
          if defined $kase->{err} && !ref $kase->{err};
      }
    }
  }
  return;
}

# Run one corpus section, failing loudly when it would run ZERO cases. A
# renamed section or a fixture that compiled to an empty `set` used to
# pass silently, which defeats the point of a shared oracle. EVERY
# corpus-backed test goes through here (mirrors ts/py). Each section is
# one assertion; omni's failure message carries the entry index, the entry
# and both values.
sub runsection {
  my ($name, $subject) = @_;

  my $section = (ref($spec) eq 'HASH') ? $spec->{$name} : undef;
  unless (ref($section) eq 'HASH') {
    fail("corpus section '$name' missing - check the name against .sdk/test/primary/");
    return;
  }
  my $basic = $section->{basic};
  unless (ref($basic) eq 'HASH' && ref($basic->{set}) eq 'ARRAY') {
    fail("corpus section '$name' has no basic.set list");
    return;
  }
  if (0 == scalar(@{ $basic->{set} }) && !$PENDING{$name}) {
    fail("corpus section '$name' is EMPTY - zero cases would run; add cases, "
      . 'or mark the fixture PENDING in .sdk/test/primary/');
    return;
  }

  my $ok = eval { $runset->($basic, $subject); 1 };
  if ($ok) { pass("$name.basic") }
  else {
    my $err = $@;
    fail("$name.basic");
    diag("$name.basic: $err");
  }
  return;
}

# (value, err) pair convention -> value-or-die, omni's shape.
sub _unwrap {
  my ($val, $err) = @_;
  die $err if defined $err;
  return $val;
}

sub _err_from_map {
  my ($m) = @_;
  return undef unless ref($m) eq 'HASH';
  my $msg = $m->{message};
  return undef unless defined $msg && !ref $msg && '' ne $msg;
  my $code = defined $m->{code} ? $m->{code} : '';
  return ProjectNameError->new($code, $msg);
}

sub make_test_ctx {
  my ($c, $u, $overrides) = @_;
  my $ctxmap = {
    'opname' => 'load',
    'client' => $c,
    'utility' => $u,
  };
  if ($overrides) {
    $ctxmap->{$_} = $overrides->{$_} for keys %$overrides;
  }
  return $u->{make_context}->($ctxmap, $c->get_root_ctx);
}

sub make_test_full_ctx {
  my ($c, $u) = @_;
  my $ctx = make_test_ctx($c, $u, undef);
  $ctx->{point} = {
    'parts' => ['items', '{id}'],
    'args' => { 'params' => [{ 'name' => 'id', 'reqd' => Voxgig::Struct::JTRUE() }] },
    'params' => ['id'],
    'alias' => {},
    'select' => {},
    'active' => Voxgig::Struct::JTRUE(),
    'transform' => {},
  };
  $ctx->{match} = { 'id' => 'item01' };
  $ctx->{reqmatch} = { 'id' => 'item01' };
  return $ctx;
}

# DEF blocks are read from the LOADED spec, so clone before the in-place
# model conversion.
sub _def_setup {
  my ($name) = @_;
  my $section = (ref($spec) eq 'HASH') ? $spec->{$name} : undef;
  my $setup = (ref($section) eq 'HASH' && ref($section->{DEF}) eq 'HASH'
    && ref($section->{DEF}{setup}) eq 'HASH') ? $section->{DEF}{setup}{a} : undef;
  return undef unless ref($setup) eq 'HASH';
  return ProjectNameOmni::tostruct(Voxgig::Omni::Util::clone($setup));
}


# Where this SDK's prepare_auth actually puts the credential: the name is the
# API's OWN scheme name, not always `authorization`, so it is discovered by
# running prepare_auth once.
sub _auth_credential {
  my ($auth_client) = @_;
  my $auth_utility = $auth_client->get_utility;
  my $ctx = ProjectNameContext->new({
    'client' => $auth_client,
    'utility' => $auth_utility,
    'opname' => 'load',
  }, undef);
  $ctx->{spec} = ProjectNameSpec->new({
    'headers' => {}, 'query' => {}, 'step' => 's' });
  my (undef, $err) = $auth_utility->{prepare_auth}->($ctx);
  return undef if defined $err;
  for my $where ('headers', 'query') {
    # A cookie credential rides the header bag, because a cookie IS a header.
    my $bag = 'query' eq $where ? $ctx->{spec}{query} : $ctx->{spec}{headers};
    for my $name (keys %{ $bag || {} }) {
      return { 'where' => $where, 'name' => $name };
    }
  }
  return undef;
}


# Rename the corpus's `headers` bag to the real container, and the
# `authorization` key inside it to the real credential name. Applied only to
# the prepareAuth section, so real header assertions elsewhere are untouched.
sub _retarget_auth {
  my ($node, $cred) = @_;

  if (ref($node) eq 'ARRAY') {
    return [ map { _retarget_auth($_, $cred) } @$node ];
  }
  return $node unless ref($node) eq 'HASH';

  my $out = {};
  for my $key (keys %$node) {
    if ('headers' eq $key) {
      my $bag = {};
      my $inner = ref($node->{$key}) eq 'HASH' ? $node->{$key} : {};
      for my $bagkey (keys %$inner) {
        my $name = 'authorization' eq $bagkey ? $cred->{name} : $bagkey;
        $bag->{$name} = _retarget_auth($inner->{$bagkey}, $cred);
      }
      $out->{ $cred->{where} } = $bag;
    }
    else {
      $out->{$key} = _retarget_auth($node->{$key}, $cred);
    }
  }
  return $out;
}


# === exists ===

for my $name (qw(
  clean done make_error feature_add feature_hook feature_init fetcher
  make_fetch_def make_context make_options make_request make_response
  make_result make_point make_spec make_url param prepare_auth prepare_body
  prepare_headers prepare_method prepare_params prepare_path prepare_query
  result_basic result_body result_headers transform_request transform_response
)) {
  ok(ref $utility->{$name} eq 'CODE', "$name should not be nil");
}


# === clean ===

{
  my $ctx = make_test_ctx($client, $utility, undef);
  my $val = { 'key' => 'secret123', 'name' => 'test' };
  my $cleaned = $utility->{clean}->($ctx, $val);
  ok(defined $cleaned, 'clean basic: cleaned should not be nil');
}


# === done ===

runsection('done', sub {
  my ($view) = @_;
  return $utility->{done}->(ProjectNameOmni::livectx($view));
});


# === makeError ===

runsection('makeError', sub {
  my ($view, $errmap) = @_;
  my $ctx = ProjectNameOmni::livectx($view);
  my $err = _err_from_map($errmap);
  # make_error dies with the constructed error on the default (throw)
  # path; omni matches it against the entry's err.
  return $utility->{make_error}->($ctx, $err);
});

{
  my $ctx = make_test_full_ctx($client, $utility);
  $ctx->{ctrl}{throw_err} = 0;
  $ctx->{result} = ProjectNameResult->new({
    'ok' => 0,
    'resdata' => { 'id' => 'safe01' },
  });

  # Opt-out path: throw_err disabled -> returns the bare result data, no die.
  my $out = $utility->{make_error}->($ctx, $ctx->make_error('test_code', 'test message'));
  ok(Voxgig::Struct::ismap($out), 'make_error no-throw returns hash result');
  is($out->{id}, 'safe01', 'make_error no-throw expected id=safe01');
}


# === featureAdd ===

{
  my $ctx = make_test_ctx($client, $utility, undef);
  my $start_len = scalar @{ $client->{features} };

  my $feature = ProjectNameBaseFeature->new;
  $utility->{feature_add}->($ctx, $feature);

  is(scalar @{ $client->{features} }, $start_len + 1, 'feature_add basic');
}


# === featureHook ===

{
  my $hook_client = ProjectNameSDK->test(undef, undef);
  my $hook_utility = $hook_client->get_utility;
  my $ctx = make_test_ctx($hook_client, $hook_utility, undef);

  my $called = 0;
  my $hook_feature = TestHookFeature->new(sub { $called = 1 });
  $hook_client->{features} = [$hook_feature];

  $hook_utility->{feature_hook}->($ctx, 'TestHook');
  ok($called, 'feature_hook basic: expected TestHook to be called');
}


# === featureInit ===

{
  my $init_client = ProjectNameSDK->test(undef, undef);
  my $init_utility = $init_client->get_utility;
  my $ctx = make_test_ctx($init_client, $init_utility, undef);
  ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{feature})->{initfeat} =
    { 'active' => Voxgig::Struct::JTRUE() };

  my $init_called = 0;
  my $feature = TestInitFeature->new('initfeat', 1, sub { $init_called = 1 });

  $init_utility->{feature_init}->($ctx, $feature);
  ok($init_called, 'feature_init basic: expected init to be called');
}

{
  my $init_client = ProjectNameSDK->test(undef, undef);
  my $init_utility = $init_client->get_utility;
  my $ctx = make_test_ctx($init_client, $init_utility, undef);
  ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{feature})->{nofeat} =
    { 'active' => Voxgig::Struct::JFALSE() };

  my $init_called = 0;
  my $feature = TestInitFeature->new('nofeat', 0, sub { $init_called = 1 });

  $init_utility->{feature_init}->($ctx, $feature);
  ok(!$init_called, 'feature_init inactive: init NOT called for inactive feature');
}


# === fetcher ===

{
  my $calls = [];
  my $live_client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({
    'auth' => { 'active' => 0 },
    # Concrete base: a live construction must satisfy any server variables
    # a templated base URL declares; a literal base sidesteps the
    # requirement.
    'base' => 'http://localhost:8080',
    'system' => {
      'fetch' => sub {
        my ($url, $fetchdef) = @_;
        push @$calls, { 'url' => $url, 'init' => $fetchdef };
        return ({ 'status' => 200, 'statusText' => 'OK' }, undef);
      },
    },
  }));
  my $live_utility = $live_client->get_utility;
  my $ctx = $live_utility->{make_context}->({
    'opname' => 'load',
    'client' => $live_client,
    'utility' => $live_utility,
  }, undef);

  my $fetchdef = { 'method' => 'GET', 'headers' => {} };
  my (undef, $err) = $live_utility->{fetcher}->($ctx, 'http://example.com/test', $fetchdef);
  ok(!defined $err, "fetcher live: expected no error, got: " . (defined $err ? "$err" : ''));
  is(scalar @$calls, 1, 'fetcher live: expected 1 call');
  is($calls->[0]{url}, 'http://example.com/test', 'fetcher live: url passed through');
}

{
  my $blocked_client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({
    'auth' => { 'active' => 0 },
    'base' => 'http://localhost:8080',
    'system' => {
      'fetch' => sub { return ({}, undef) },
    },
  }));
  $blocked_client->{mode} = 'test';

  my $blocked_utility = $blocked_client->get_utility;
  my $ctx = $blocked_utility->{make_context}->({
    'opname' => 'load',
    'client' => $blocked_client,
    'utility' => $blocked_utility,
  }, undef);

  my $fetchdef = { 'method' => 'GET', 'headers' => {} };
  my (undef, $err) = $blocked_utility->{fetcher}->($ctx, 'http://example.com/test', $fetchdef);
  ok(defined $err, 'fetcher blocked: expected error for test mode fetch');
  like("$err", qr/blocked/, 'fetcher blocked: error contains "blocked"');
}

# A Django route answers its slashless form with a relative Location. The
# transport follows each hop, and answers a "manual" fetch with the 3xx.
SKIP: {
  require IO::Socket::INET;
  require POSIX;
  my $server = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 5, ReuseAddr => 1,
    Timeout => 30);
  pipe(my $seen_r, my $seen_w) or skip('no pipe', 6);
  my $pid = fork();
  skip('no fork', 6) unless defined $pid;
  if (0 == $pid) {
    close $seen_r;
    $seen_w->autoflush(1);
    my %moved = ('/redirect/r1' => [301, '/redirect/r1/'], '/redirect/r1/' => [308, 'done']);
    for (1 .. 4) {
      my $sock = $server->accept or last;
      my (undef, $path) = split / /, (<$sock> // '');
      while (defined(my $line = <$sock>)) { last if $line =~ /\A\r?\n\z/ }
      print {$seen_w} "$path\n";
      my $hop = $moved{$path // ''};
      my $body = ($path // '') eq '/redirect/r1/done' ? '{"id":"r1"}' : '';
      print {$sock} 'HTTP/1.1 ' . ($hop ? $hop->[0] : '' eq $body ? 404 : 200) . " X\r\n"
        . ($hop ? "Location: $hop->[1]\r\n" : '') . "Content-Type: application/json\r\n"
        . 'Content-Length: ' . length($body) . "\r\nConnection: close\r\n\r\n" . $body;
      close $sock;
    }
    # Windows forks a thread, where _exit ends the whole test process.
    $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
  }
  close $seen_w;
  my $base = 'http://127.0.0.1:' . $server->sockport;
  close $server;

  # A project may start cache for every client, which would answer the second.
  my $live_client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ 'base' => $base, 'auth' => { 'active' => 0 },
    'feature' => { 'cache' => { 'active' => 0 } } }));
  my $live_utility = $live_client->get_utility;
  my $ctx = $live_utility->{make_context}->({
    'opname' => 'load',
    'client' => $live_client,
    'utility' => $live_utility,
  }, undef);

  my ($res, $err) = $live_utility->{fetcher}->($ctx, "$base/redirect/r1", { 'method' => 'GET', 'headers' => {} });
  ok(!defined $err, 'fetcher redirect: no error');
  is($res && $res->{status}, 200, 'fetcher redirect: the last hop answers');
  is_deeply($res && $res->{json}->(), { 'id' => 'r1' }, 'fetcher redirect: its body is read');

  my ($manual, $merr) = $live_utility->{fetcher}->($ctx, "$base/redirect/r1",
    { 'method' => 'GET', 'headers' => {}, 'redirect' => 'manual' });
  ok(!defined $merr, 'fetcher redirect manual: no error');
  is($manual && $manual->{status}, 301, 'fetcher redirect manual: answered by the 301');

  my $seen = do { local $/; <$seen_r> };
  waitpid($pid, 0);
  is($seen, "/redirect/r1\n/redirect/r1/\n/redirect/r1/done\n/redirect/r1\n", 'fetcher redirect: each hop is sent');
}

my $REDIRECT_SECRET = 'REDIRECT-SECRET-q7w3e9r1';
my @REDIRECT_CREDENTIALS = qw(authorization cookie x-api-key private-token x-acme-auth);

# x-acme-auth is not a sensitive name: a credential by the value it holds.
sub redirect_headers {
  return {
    'authorization' => "Bearer $REDIRECT_SECRET",
    'cookie' => "sid=$REDIRECT_SECRET",
    'x-api-key' => $REDIRECT_SECRET,
    'private-token' => 'pt-12345',
    'x-acme-auth' => "v1 $REDIRECT_SECRET",
    'x-tenant' => 'acme',
  };
}

# The API's origin redirects; the other origin, another port, records what
# reaches it. One child serves both, recording each request, until it is told
# to stop. The secret is registered as a caller registers a value to mask, in
# clean.values, which every SDK takes. Answers the response, the error and
# what arrived.
sub redirect_fetch {
  my ($options, $path, $fetchdef) = @_;
  require IO::Socket::INET;
  require IO::Select;
  require POSIX;
  my @listen = (LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 5, ReuseAddr => 1);
  my $api = IO::Socket::INET->new(@listen);
  my $other = IO::Socket::INET->new(@listen);
  my ($apiport, $otherbase) = ($api->sockport, 'http://127.0.0.1:' . $other->sockport);
  pipe(my $seen_r, my $seen_w) or return;
  my $pid = fork();
  return unless defined $pid;
  if (0 == $pid) {
    close $seen_r;
    $seen_w->autoflush(1);
    my %routes = ('/out' => [302, "$otherbase/landed"], '/out307' => [307, "$otherbase/landed"],
      '/in' => [302, '/landed']);
    my $select = IO::Select->new($api, $other);
    my @records;
    SERVE: while (my @ready = $select->can_read(20)) {
      for my $srv (@ready) {
        my $sock = $srv->accept or next;
        my ($method, $rpath) = split / /, (<$sock> // '');
        last SERVE if '/stop' eq ($rpath // '');
        my ($length, $sent, @headers) = (0, '');
        while (defined(my $line = <$sock>)) {
          my ($name, $value) = $line =~ /\A([^:]+):\s*(.*?)\r?\n\z/ or last;
          push @headers, lc($name) . "=$value";
          $length = $value if 'content-length' eq lc $name;
        }
        read($sock, $sent, $length) if $length;
        push @records, join("\t", $srv == $api ? 'api' : 'other', $method, $rpath, $sent, @headers);
        my $hop = $srv == $api ? $routes{$rpath} : undef;
        my $body = $hop ? '' : '{"id":"r1"}';
        print {$sock} 'HTTP/1.1 ' . ($hop ? $hop->[0] : 200) . " X\r\n"
          . ($hop ? "Location: $hop->[1]\r\n" : '') . "Content-Type: application/json\r\n"
          . 'Content-Length: ' . length($body) . "\r\nConnection: close\r\n\r\n" . $body;
        close $sock;
      }
    }
    # Written once told to stop: perl's Windows pipe holds 512 bytes, and a
    # record written before the answer blocks the child until the parent
    # reads, which it does only after the stop.
    print {$seen_w} "$_\n" for @records;
    close $seen_w;
    # Windows forks a thread, where _exit ends the whole test process.
    $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
  }
  close $_ for $seen_w, $api, $other;

  my $base = "http://127.0.0.1:$apiport";
  my $live_client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ 'base' => $base,
    'auth' => { 'active' => 0 }, %$options,
    'clean' => { %{ $options->{clean} || {} }, 'values' => [$REDIRECT_SECRET] } }));
  my $live_utility = $live_client->get_utility;
  my $ctx = $live_utility->{make_context}->({ 'opname' => 'load' }, $live_client->get_root_ctx);
  my ($res, $err) = $live_utility->{fetcher}->($ctx, "$base$path", $fetchdef);

  my $stop = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $apiport);
  print {$stop} "GET /stop HTTP/1.0\r\n\r\n" if $stop;
  my @arrived;
  while (defined(my $line = <$seen_r>)) {
    chomp $line;
    my ($where, $method, $rpath, $sent, @headers) = split /\t/, $line, -1;
    push @arrived, { 'where' => $where, 'method' => $method, 'path' => $rpath, 'body' => $sent,
      'headers' => { map { split /=/, $_, 2 } @headers } };
  }
  waitpid($pid, 0);
  return ($res, $err, \@arrived);
}

sub redirect_arrivals {
  my ($arrived) = @_;
  return [ map { "$_->{where} $_->{path}" } @$arrived ];
}

for my $case (['', {}], [', with clean switched off', { 'clean' => { 'active' => 0 } }]) {
  SKIP: {
    my ($label, $options) = @$case;
    my ($res, $err, $arrived) = redirect_fetch($options, '/out',
      { 'method' => 'GET', 'headers' => redirect_headers() });
    skip('no fork', 15) unless $arrived;
    ok(!defined $err, "fetcher redirect to another origin$label: no error");
    is($res && $res->{status}, 200, "fetcher redirect to another origin$label: the last hop answers");
    is_deeply(redirect_arrivals($arrived), ['api /out', 'other /landed'],
      "fetcher redirect to another origin$label: each hop is sent");
    for my $name (@REDIRECT_CREDENTIALS) {
      ok(defined $arrived->[0]{headers}{$name}, "fetcher redirect$label: the API itself is sent $name");
      ok(!defined $arrived->[1]{headers}{$name}, "fetcher redirect$label: another origin is not sent $name");
    }
    is($arrived->[1]{headers}{'x-tenant'}, 'acme', "fetcher redirect$label: another origin is sent x-tenant");
    unlike(join("\n", %{ $arrived->[1]{headers} || {} }), qr/\Q$REDIRECT_SECRET\E/,
      "fetcher redirect$label: another origin is sent no secret");
  }
}

SKIP: {
  my ($res, $err, $arrived) = redirect_fetch({}, '/in', { 'method' => 'GET', 'headers' => redirect_headers() });
  skip('no fork', 9) unless $arrived;
  ok(!defined $err, 'fetcher redirect on the same origin: no error');
  is($res && $res->{status}, 200, 'fetcher redirect on the same origin: the last hop answers');
  is_deeply(redirect_arrivals($arrived), ['api /in', 'api /landed'],
    'fetcher redirect on the same origin: each hop is sent');
  ok(defined $arrived->[1]{headers}{$_}, "fetcher redirect on the same origin: keeps $_")
    for @REDIRECT_CREDENTIALS, 'x-tenant';
}

# A PUT follows nothing. A GET follows, and HTTP::Tiny sends the body it is given.
for my $method ('PUT', 'GET') {
  SKIP: {
    my ($res, $err, $arrived) = redirect_fetch({}, '/out307',
      { 'method' => $method, 'headers' => redirect_headers(), 'body' => "BODY-$REDIRECT_SECRET" });
    skip('no fork', 4) unless $arrived;
    my $label = "fetcher redirect, a $method with a body";
    ok(!defined $err, "$label: no error");
    is($res && $res->{status}, 307, "$label: answered by the 307");
    is_deeply(redirect_arrivals($arrived), ['api /out307'], "$label: another origin is sent nothing");
    is($arrived->[0]{body}, "BODY-$REDIRECT_SECRET", "$label: the API itself is sent it");
  }
}

# A 3xx is let go once its hop is taken; one whose hop would carry a body to
# another origin is the answer, handed on whole.
{
  my %released;
  my %routes = ('http://api.test/out307' => [307, 'http://other.test/landed'],
    'http://api.test/in' => [302, '/landed']);
  no warnings qw(redefine once);
  local *ProjectNameUtilities::_send_once = sub {
    my ($url) = @_;
    my $hop = $routes{$url};
    my $status = $hop ? $hop->[0] : 200;
    my $name = $status . ' ' . ($url =~ s{\Ahttp://[^/]+}{}r);
    $released{$name} = 0;
    return ({ 'status' => $status, 'statusText' => 'X',
      'headers' => $hop ? { 'location' => $hop->[1] } : {}, 'body' => '', 'json' => sub { undef },
      'cancel' => sub { $released{$name}++ } }, undef);
  };
  my ($moved) = $ProjectNameUtilities::DefaultHttpFetch->('http://api.test/out307',
    { 'method' => 'GET', 'headers' => {}, 'body' => 'B' }, undef);
  my ($landed) = $ProjectNameUtilities::DefaultHttpFetch->('http://api.test/in',
    { 'method' => 'GET', 'headers' => {} }, undef);
  is_deeply([$moved && $moved->{status}, $landed && $landed->{status}, \%released],
    [307, 200, { '307 /out307' => 0, '302 /in' => 1, '200 /landed' => 0 }],
    'fetcher redirect: a 3xx is let go only once its hop is taken: '
    . join(', ', map { "$_ $released{$_}" } sort keys %released));
}

# Nothing listens on port 9: a request the guard let through fails there.
{
  my $live_client = ProjectNameSDK->new(ProjectNameTestRunner::at_path(
    { 'base' => 'http://127.0.0.1:9', 'auth' => { 'active' => 0 } }));
  my $live_utility = $live_client->get_utility;
  my $ctx = $live_utility->{make_context}->({
    'opname' => 'create',
    'client' => $live_client,
    'utility' => $live_utility,
  }, undef);
  my $url = 'http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01';
  local $ENV{VOXGIG_GETONLY_GUARD} = 'TRUE';

  my (undef, $err) = $live_utility->{fetcher}->($ctx, $url, { 'method' => 'POST', 'headers' => {} });
  is(ref $err && $err->{code}, 'fetch_getonly_block', 'fetcher getonly: a POST is refused');
  like($err->{msg}, qr{\[GET-ONLY GUARD\] blocked POST /planet/p1}, 'fetcher getonly: names the path');
  unlike($err->{msg}, qr/GUARDKEY01/, 'fetcher getonly: leaves out the query');

  my (undef, $geterr) = $live_utility->{fetcher}->($ctx, $url, { 'method' => 'GET', 'headers' => {} });
  ok(defined $geterr && !(ref $geterr && 'fetch_getonly_block' eq ($geterr->{code} // '')),
    'fetcher getonly: a GET reaches the closed port');
}


# === makeContext ===

runsection('makeContext', sub {
  my ($vin) = @_;
  return undef unless ref($vin) eq 'HASH';
  my $ctx = $utility->{make_context}->($vin, undef);
  my $out = { 'id' => $ctx->{id} };
  if ($ctx->{op}) {
    $out->{op} = {
      'name' => $ctx->{op}{name},
      'input' => $ctx->{op}{input},
    };
  }
  return $out;
});


# === makeFetchDef ===

{
  my $ctx = make_test_full_ctx($client, $utility);
  $ctx->{spec} = ProjectNameSpec->new({
    'base' => 'http://localhost:8080',
    'prefix' => '/api',
    'path' => 'items/{id}',
    'suffix' => '',
    'params' => { 'id' => 'item01' },
    'query' => {},
    'headers' => { 'content-type' => 'application/json' },
    'method' => 'GET',
    'step' => 'start',
  });
  $ctx->{result} = ProjectNameResult->new({});

  my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  ok(!defined $err, 'make_fetch_def basic: no error');
  is($fetchdef->{method}, 'GET', 'make_fetch_def basic: method');
  like(($fetchdef->{url} || ''), qr{/api/items/item01}, 'make_fetch_def basic: url');
  is($fetchdef->{headers}{'content-type'}, 'application/json',
    'make_fetch_def basic: headers');
  ok(!defined $fetchdef->{body}, 'make_fetch_def basic: nil body');
}

{
  my $ctx = make_test_full_ctx($client, $utility);
  $ctx->{spec} = ProjectNameSpec->new({
    'base' => 'http://localhost:8080',
    'prefix' => '',
    'path' => 'items',
    'suffix' => '',
    'params' => {},
    'query' => {},
    'headers' => {},
    'method' => 'POST',
    'step' => 'start',
    'body' => { 'name' => 'test' },
  });
  $ctx->{result} = ProjectNameResult->new({});

  my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  ok(!defined $err, 'make_fetch_def body: no error');
  is($fetchdef->{method}, 'POST', 'make_fetch_def body: method');
  my $body_str = $fetchdef->{body};
  ok(defined $body_str && !ref $body_str, 'make_fetch_def body: expected body string');
  like($body_str, qr/"name"/, 'make_fetch_def body: body content');
}

{
  my $ctx = make_test_full_ctx($client, $utility);
  $ctx->{spec} = ProjectNameSpec->new({
    'base' => 'http://localhost:8080', 'prefix' => '', 'path' => 'items', 'suffix' => '',
    'params' => {}, 'query' => {}, 'headers' => {}, 'method' => 'POST', 'step' => 'start',
    'body' => { 'thing' => { 'items' => [1, Voxgig::Struct::JTRUE(), { 'box' => 'a  b' }] } },
  });
  $ctx->{result} = ProjectNameResult->new({});

  my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  ok(!defined $err, 'make_fetch_def compact body: no error');
  is($fetchdef->{body}, '{"thing":{"items":[1,true,{"box":"a  b"}]}}',
    'make_fetch_def compact body: no indentation');

  # A string on a point that declares no JSON body goes as given.
  my $given = qq({\n  "box": 1\n});
  $ctx->{spec}{body} = $given;
  ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  ok(!defined $err, 'make_fetch_def string body: no error');
  is($fetchdef->{body}, $given, 'make_fetch_def string body: as given');
}

{
  my $ctx = make_test_full_ctx($client, $utility);
  $ctx->{spec} = ProjectNameSpec->new({
    'base' => 'http://localhost:8080', 'prefix' => '', 'path' => 'items', 'suffix' => '',
    'params' => {}, 'query' => {}, 'headers' => {}, 'method' => 'POST', 'step' => 'start',
    'body' => { 'n' => [1234567.89, 0.1234567890123456, 9007199254740993] },
  });
  $ctx->{result} = ProjectNameResult->new({});

  my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  ok(!defined $err, 'make_fetch_def number digits: no error');
  is($fetchdef->{body}, '{"n":[1234567.89,0.1234567890123456,9007199254740993]}',
    'make_fetch_def number digits: every digit');
}


# === makeOptions ===

runsection('makeOptions', sub {
  my ($vin) = @_;
  $vin = {} unless ref($vin) eq 'HASH';
  # Test mode, so a case may leave out an option this SDK requires.
  my $options = { %{ $vin->{options} // {} } };
  ProjectNameTestRunner::place($options, ProjectNameTestRunner::path_of('test.active'), Voxgig::Struct::JTRUE());
  my $ctx = $utility->{make_context}->({ 'options' => $options, 'config' => $vin->{config} }, undef);
  $ctx->{client} = $client;
  $ctx->{utility} = $utility;
  return $utility->{make_options}->($ctx);
});


# === makeRequest ===

runsection('makeRequest', sub {
  my ($view) = @_;
  my $ctx = ProjectNameOmni::livectx($view);
  $ctx->{options} = $client->options;
  return _unwrap($utility->{make_request}->($ctx));
});


# === makeResponse ===

runsection('makeResponse', sub {
  my ($view) = @_;
  return _unwrap($utility->{make_response}->(ProjectNameOmni::livectx($view)));
});


# === makeResult ===

{
  my $ctx = make_test_full_ctx($client, $utility);
  $ctx->{spec} = ProjectNameSpec->new({
    'base' => 'http://localhost:8080',
    'prefix' => '/api',
    'path' => 'items/{id}',
    'suffix' => '',
    'params' => { 'id' => 'item01' },
    'query' => {},
    'headers' => {},
    'method' => 'GET',
    'step' => 'start',
  });
  $ctx->{result} = ProjectNameResult->new({
    'ok' => 1,
    'status' => 200,
    'statusText' => 'OK',
    'headers' => {},
    'resdata' => { 'id' => 'item01', 'name' => 'Test' },
  });

  my ($result, $err) = $utility->{make_result}->($ctx);
  ok(!defined $err, 'make_result basic: no error');
  is($result->{status}, 200, 'make_result basic: status');
}

{
  my $ctx = make_test_full_ctx($client, $utility);
  $ctx->{spec} = undef;
  $ctx->{result} = ProjectNameResult->new({
    'ok' => 1, 'status' => 200, 'statusText' => 'OK', 'headers' => {},
  });
  my (undef, $err) = $utility->{make_result}->($ctx);
  ok(defined $err, 'make_result: expected error for nil spec');
}

{
  my $ctx = make_test_full_ctx($client, $utility);
  $ctx->{spec} = ProjectNameSpec->new({ 'step' => 'start' });
  $ctx->{result} = undef;
  my (undef, $err) = $utility->{make_result}->($ctx);
  ok(defined $err, 'make_result: expected error for nil result');
}


# === makeSpec ===

{
  my $spec_client = ProjectNameSDK->test(undef, _def_setup('makeSpec'));

  runsection('makeSpec', sub {
    my ($view) = @_;
    my $ctx = ProjectNameOmni::livectx($view);
    $ctx->{client} = $spec_client;
    $ctx->{options} = $spec_client->options;
    return _unwrap($utility->{make_spec}->($ctx));
  });
}


# === makePoint ===

# Driven from the corpus like every other section; the single-point
# sanity case is kept below.
runsection('makePoint', sub {
  my ($view) = @_;
  my $ctx = ProjectNameOmni::livectx($view);
  my ($point, $err) = $utility->{make_point}->($ctx);
  # The corpus asserts refusals by code (`match: {out: {code: ...}}`), so
  # an error is the RESULT here, flattened to the map the corpus reads.
  return ProjectNameOmni::errify($err) if defined $err;
  return $point;
});

{
  my $ctx = make_test_ctx($client, $utility, undef);
  my $point = {
    'parts' => ['items', '{id}'],
    'args' => { 'params' => [] },
    'params' => [],
    'alias' => {},
    'select' => {},
    'active' => Voxgig::Struct::JTRUE(),
    'transform' => {},
  };
  $ctx->{op}{points} = [$point];

  my (undef, $err) = $utility->{make_point}->($ctx);
  ok(!defined $err, 'make_point basic: no error');
  ok(defined $ctx->{point}, 'make_point basic: expected point to be set');
}


# === makeUrl ===

runsection('makeUrl', sub {
  my ($view) = @_;
  my $ctx = ProjectNameOmni::livectx($view);
  $ctx->{result} = ProjectNameResult->new({}) unless $ctx->{result};
  return _unwrap($utility->{make_url}->($ctx));
});


# === operator ===

runsection('operator', sub {
  my ($vin) = @_;
  $vin = {} unless ref($vin) eq 'HASH';
  my $op = ProjectNameOperation->new($vin);
  return {
    'entity' => $op->{entity},
    'name' => $op->{name},
    'input' => $op->{input},
    'points' => $op->{points},
  };
});


# === param ===

runsection('param', sub {
  my ($view, $name) = @_;
  my $paramdef = defined $name && !ref $name ? { name => $name } : $name;
  return $utility->{param}->(ProjectNameOmni::livectx($view), $paramdef);
});


# === prepareAuth ===

SKIP: {
  # Read from the config, never from a probe: a probe that finds no
  # credential is the regression this section exists to catch.
  skip("this SDK's config declares no auth, so it places no credential", 2)
    unless exists ProjectNameTestRunner::at_home(ProjectNameConfig::make_config()->{options} // {})->{auth};

  # The case sends its key as given: a scheme that encodes or signs it cannot.
  my $given = _def_setup('prepareAuth') // {};
  my $setup = ProjectNameTestRunner::keyed($given, ProjectNameTestRunner::RAW());
  skip(defined ProjectNameTestRunner::keyed($given) ? ProjectNameTestRunner::UNRAW()
    : ProjectNameTestRunner::UNKEYED(), 2) unless defined $setup;
  my $auth_client = ProjectNameSDK->test(undef, $setup);

  # The corpus writes the credential as `headers.authorization`: a
  # PLACEHOLDER each runner points at the container and name this API
  # actually uses.
  my $cred = _auth_credential($auth_client);
  ok(defined $cred, 'prepare_auth placed a credential in headers or query');

  # An absent section is runsection's report to make.
  my $section = ref($spec) eq 'HASH' ? $spec->{prepareAuth} : undef;
  my $swap = ref($section) eq 'HASH' && defined $cred
    && !('headers' eq $cred->{where} && 'authorization' eq $cred->{name});
  my $original = $swap ? $section->{basic} : undef;
  $section->{basic} = _retarget_auth($original, $cred) if $swap;

  runsection('prepareAuth', sub {
    my ($view) = @_;
    my $ctx = ProjectNameOmni::livectx($view);
    # The client's own option table, scheme and all, not the options the
    # harness filled in from its own client.
    $ctx->{client} = $auth_client;
    $ctx->{options} = undef;
    return _unwrap($utility->{prepare_auth}->($ctx));
  });

  $section->{basic} = $original if $swap;
}


# === prepareBody ===

runsection('prepareBody', sub {
  my ($view) = @_;
  return $utility->{prepare_body}->(ProjectNameOmni::livectx($view));
});


# === body codecs ===

# A codec section a project's corpus has not pulled yet is skipped, as is one
# for a codec this SDK was generated without: its model has no such point.
sub runcodec {
  my ($name, $kind, $codec, $subject) = @_;
  my $label = "$name.$kind";
  SKIP: {
    my $section = ref($spec) eq 'HASH' && ref($spec->{$name}) eq 'HASH'
      ? $spec->{$name}{$kind} : undef;
    skip("this project's test.json has no $label section", 1) unless ref($section) eq 'HASH';
    skip("this SDK was generated without a $codec codec", 1)
      if defined $codec && ref $utility->{codec}{$codec} ne 'CODE';
    unless (ref($section->{set}) eq 'ARRAY' && @{ $section->{set} }) {
      fail("test corpus section '$label' is EMPTY");
      return;
    }
    my $ok = eval { $runset->($section, $subject); 1 };
    if ($ok) { pass($label) }
    else { fail($label); diag("$label: $@") }
  }
  return;
}

sub _latin1_bytes {
  my ($text) = @_;
  my $bytes = "$text";
  utf8::downgrade($bytes);
  return $bytes;
}

sub _latin1_text {
  my ($bytes) = @_;
  return $bytes unless defined $bytes && !ref $bytes;
  my $text = "$bytes";
  utf8::upgrade($text);
  return $text;
}

# `source$` is a source built by binary->bytes, `bytes$` bytes; both latin1.
# A `blob` flag builds the same source: perl has no blob type.
sub sourced {
  my ($val) = @_;
  return [ map { sourced($_) } @$val ] if ref($val) eq 'ARRAY';
  return $val unless ref($val) eq 'HASH' && !ProjectNameOmni::isview($val);
  if (defined $val->{'source$'} && !ref $val->{'source$'}) {
    return $client->binary->bytes(_latin1_bytes($val->{'source$'}),
      { name => $val->{name}, type => $val->{type} });
  }
  return _latin1_bytes($val->{'bytes$'}) if defined $val->{'bytes$'} && !ref $val->{'bytes$'};
  return { map { ($_ => sourced($val->{$_})) } keys %$val };
}

sub _raise {
  my ($val) = @_;
  die $val if Scalar::Util::blessed($val) && $val->isa('ProjectNameError');
  return $val;
}

for my $kind (qw(form multipart raw)) {
  runcodec('prepareBody', $kind, ('raw' eq $kind ? undef : $kind), sub {
    my ($view) = @_;
    my $ctx = ProjectNameOmni::livectx($view);
    local $ctx->{utility}{multipart_boundary} = sub { 'BOUNDARY' };
    $ctx->{reqdata} = sourced($ctx->{reqdata});
    $ctx->{reqmatch} = sourced($ctx->{reqmatch});
    $ctx->{spec} = { 'headers' => {} };
    my $body = _latin1_text(_raise($ctx->{utility}{prepare_body}->($ctx)));
    my $type = $ctx->{spec}{headers}{'content-type'};
    return defined $type ? { 'type' => $type, 'body' => $body } : { 'body' => $body };
  });
}

runcodec('resultBody', 'raw', 'raw', sub {
  my ($view) = @_;
  my $ctx = ProjectNameOmni::livectx($view);
  $ctx->{response}{body} = sourced($ctx->{response}{body});
  my $result = $ctx->{utility}{result_body}->($ctx);
  _raise($result->{err});
  my $transfer = $ctx->{ctrl}{transfer};
  $transfer->{bytes} = _latin1_text($transfer->{bytes})
    if ref $transfer eq 'HASH' && defined $transfer->{bytes};
  return $result;
});

runcodec('makeFetchDef', 'encoded', undef, sub {
  my ($view) = @_;
  my $ctx = ProjectNameOmni::livectx($view);
  $ctx->{spec}{body} = sourced($ctx->{spec}{body});
  local $ctx->{utility}{make_url} = sub { ($ctx->{spec}{url}, undef) };
  my $fetchdef = _unwrap($ctx->{utility}{make_fetch_def}->($ctx));
  return { %$fetchdef, 'body' => _latin1_text($fetchdef->{body}) };
});

runcodec('clean', 'binary', undef, sub {
  my ($cview, $val) = @_;
  my $live = ProjectNameOmni::livectx($cview);
  # The corpus writes a spec as its body and headers; the context's own spec
  # object adds every other field with its default.
  my $spec = $live->{spec};
  local $live->{spec} = { 'body' => sourced($spec->{body}), 'headers' => $spec->{headers} }
    if defined $spec;
  return $utility->{clean}->($live,
    (defined $val && !ref $val && 'spec$' eq $val) ? $live->{spec} : sourced($val));
});

{
  package HeldEntity;
  sub get_name { return 'file' }
}

my %registries;

# The clean settings a case is written for, whatever this project sets, with
# the case's own over them. A client is slow to build, so cases of the same
# settings share what one masks.
sub registry {
  my ($given) = @_;
  return $registries{ JSON::PP->new->canonical->convert_blessed->encode($given) } //= do {
    my $opts = ProjectNameTestRunner::translated({ clean => {
      active => Voxgig::Struct::JTRUE(), hint => 0, mask => '[redacted]', min => 4,
      keys => [qw(key secret token refresh password passwd authorization cookie credential signature)],
      %$given } });
    ProjectNameSDK->test(undef, $opts)->get_root_ctx->{cleancfg};
  };
}

# A call that holds what a case says it does: its client's clean settings, the
# places of its entity's links, the entity's data, and the answer.
sub holding {
  my ($held) = @_;
  my $ctx = ProjectNameContext->new({
    cleancfg => registry($held->{clean} || {}),
    config => { entity => { file => { links => $held->{links} } } },
    entity => bless({ _data => $held->{data} }, 'HeldEntity'),
    result => $held->{result} && ProjectNameResult->new($held->{result}),
    response => $held->{response} && ProjectNameResponse->new($held->{response}),
  });
  $ctx->{reqdata} = $held->{reqdata};
  return $ctx;
}

for my $kind (qw(text link)) {
  runcodec('clean', $kind, undef, sub {
    my ($held) = @_;
    return $utility->{clean}->(holding($held), $held->{value});
  });
}

# A value or a name is found whether it, or the text, holds characters or their bytes.
{
  my $characters = "cl\x{e9}-\x{65e5}\x{672c}";
  utf8::encode(my $bytes = $characters);
  my %held = ('characters' => $characters, 'bytes' => $bytes);
  for my $value (sort keys %held) {
    my $ctx = holding({ clean => { values => [$held{$value}] } });
    is($utility->{clean}->($ctx, "the $held{$_} told"), 'the [redacted] told',
      "clean: a value of $value in a text of $_") for sort keys %held;
  }
  my $link = 'https://files.test/e1?sig=aB3xYz';
  for my $name (sort keys %held) {
    for my $key (sort keys %held) {
      my $handed = holding({ links => ["file.$held{$name}"], result => { body => { file => { $held{$key} => $link } } } });
      is($utility->{clean}->($handed, "GET $link failed"), 'GET [redacted] failed',
        "clean: a link under a name of $key that the model writes in $name");
      my $masked = $utility->{clean}->(holding({ clean => { keys => [$held{$name}] } }), { $held{$key} => 'v-1' });
      is_deeply([values %$masked], ['[redacted]'], "clean: a field of $key under a name set in $name");
    }
  }
}

# A name is found in either case of its letters, in each way that a string can hold them.
{
  my $forms = sub {
    my ($plain) = @_;
    utf8::upgrade(my $characters = $plain);
    utf8::encode(my $bytes = $plain);
    return { 'characters' => $characters, 'plain characters' => $plain, 'bytes' => $bytes };
  };
  my $told = sub {
    my ($name, $key) = @_;
    return $utility->{clean}->(holding({ clean => { keys => [$name] } }), { $key => 'v-1' });
  };
  my ($names, $keys) = ($forms->("cl\x{e9}"), $forms->("CL\x{c9}"));
  for my $name (sort keys %$names) {
    is_deeply([values %{ $told->($names->{$name}, $keys->{$_}) }], ['[redacted]'],
      "clean: a field of $_ in capitals under a name set in $name") for sort keys %$keys;
  }
  my ($set, $met) = map { $forms->($_)->{characters} } "\x{c3}\x{a9}", "\x{e3}\x{a9}";
  is_deeply([values %{ $told->($set, $met) }], ['[redacted]'], 'clean: a name of characters is not decoded again');
}


# === prepareHeaders ===

runsection('prepareHeaders', sub {
  my ($view) = @_;
  return $utility->{prepare_headers}->(ProjectNameOmni::livectx($view));
});


# === prepareMethod ===

runsection('prepareMethod', sub {
  my ($view) = @_;
  return $utility->{prepare_method}->(ProjectNameOmni::livectx($view));
});


# === prepareParams ===

runsection('prepareParams', sub {
  my ($view) = @_;
  return $utility->{prepare_params}->(ProjectNameOmni::livectx($view));
});


# === preparePath ===

runsection('preparePath', sub {
  my ($view) = @_;
  return $utility->{prepare_path}->(ProjectNameOmni::livectx($view));
});


# === prepareQuery ===

runsection('prepareQuery', sub {
  my ($view) = @_;
  return $utility->{prepare_query}->(ProjectNameOmni::livectx($view));
});


# === resultBasic ===

runsection('resultBasic', sub {
  my ($view) = @_;
  my $result = $utility->{result_basic}->(ProjectNameOmni::livectx($view));

  my $out = {
    'status' => $result->{status},
    'statusText' => $result->{status_text},
  };
  if ($result->{err}) {
    $out->{err} = {
      'message' => '' . $result->{err},
    };
  }
  return $out;
});


# === resultBody ===

runsection('resultBody', sub {
  my ($view) = @_;
  return $utility->{result_body}->(ProjectNameOmni::livectx($view));
});


# === resultHeaders ===

runsection('resultHeaders', sub {
  my ($view) = @_;
  return $utility->{result_headers}->(ProjectNameOmni::livectx($view));
});


# === transformRequest ===

runsection('transformRequest', sub {
  my ($view) = @_;
  return $utility->{transform_request}->(ProjectNameOmni::livectx($view));
});


# === transformResponse ===

runsection('transformResponse', sub {
  my ($view) = @_;
  return $utility->{transform_response}->(ProjectNameOmni::livectx($view));
});

# A 204 has no body: struct's no-value sentinel is truthy, so held as resdata
# an update would take it for data and replace the entity's.
{
  my $ctx = make_test_ctx($client, $utility, undef);
  $ctx->{result} = { 'ok' => 1, 'status' => 204, 'body' => undef };
  $ctx->{spec} = { 'step' => '' };
  $ctx->{point} = { 'transform' => { 'res' => '`body.data`' } };
  my $out = $utility->{transform_response}->($ctx);
  ok(!defined $out, 'transformResponse no value: nothing is returned');
  ok(!defined $ctx->{result}{resdata}, 'transformResponse no value: resdata holds nothing');
}

done_testing();
