#!perl
# ProjectName SDK secrets feature test
#
# Behavioural tests for the secrets feature (vendored @voxgig/sekreto).
#
# The contract under test: the credential OPTION keeps its exact old meaning
# and always wins, because the feature places it FIRST in the provider
# chain (a store named `options`) - explicit-beats-lookup falls
# out of sekreto's first-hit rule rather than from special-case logic.
# With the feature inactive nothing changes at all. With it active and the
# option unset, the chain (env, dotenv, a custom provider, a vault)
# supplies the credential instead.
#
# EVERY ASSERTION IS MADE ON THE WIRE, not on the harness.
#
# This port resolves at the TRANSPORT SEAM (feature/secrets_feature.pm),
# so the credential is not visible in prepare()'s fetchdef and there is no
# useful in-process proxy for "a request went out". Each client below is
# therefore a LIVE one whose `system.fetch` is the counter - the real
# transport the SDK reaches through utility/fetcher.pm - and never
# ProjectNameSDK->test, whose test feature REPLACES that transport with an
# in-memory mock. Under the mock, "no request was sent" holds for a
# healthy SDK carrying no secrets feature at all, so the assertion would
# pin nothing.
#
# For the same reason every fail-closed case carries a CONTROL leg: the
# same construction with a WORKING provider must reach the same transport
# exactly once, carrying the credential. Only then does a zero from the
# broken provider mean REFUSED rather than UNWIRED.
#
# This file lives in a `feature/` container on purpose: `target add` trims
# it, along with the feature source and the vendored library, for a
# project whose model does not select `secrets`.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use MIME::Base64 ();
use Scalar::Util ();
use Time::HiRes ();
use Cwd ();

use ProjectNameSDK;

require(Cwd::abs_path("$FindBin::Bin/../../runner.pm"));

my $ENVPREFIX = 'PROJECTENV_TEST_SECRETS_';

my $RAWBASE = 'http://raw.test/api';
my $XBASE = 'http://exchange.test/api';


# --- Harness ---------------------------------------------------------------

# A transport that records every call it is handed, so "sent" is a fact
# about the wire rather than about a mock. Same ($res, $err) tuple shape
# utility/fetcher.pm's own transports return.
#
# `apistatus` is a SCRIPT - one status per API call, the last repeating -
# so a case can say "401 then 200" without counting calls itself.
sub counting_fetch {
  my (%opt) = @_;
  my $tokenpath = defined $opt{path} ? $opt{path} : 'auth/token';
  my $respfield = defined $opt{response} ? $opt{response} : 'access_token';
  my @tokens = @{ $opt{tokens} || ['ACCESS01', 'ACCESS02', 'ACCESS03'] };
  my @apistatus = @{ $opt{apistatus} || [200] };

  my $stub = { sent => 0, calls => [], issued => 0, apicall => -1 };

  $stub->{istoken} = sub {
    my ($url) = @_;
    return ($url =~ m{/\Q$tokenpath\E\z}) ? 1 : 0;
  };

  $stub->{fetch} = sub {
    my ($url, $fetchdef) = @_;
    $fetchdef = {} unless defined $fetchdef;
    my $headers = $fetchdef->{headers} || {};

    $stub->{sent}++;
    push @{ $stub->{calls} }, {
      'url' => $url,
      'method' => $fetchdef->{method},
      'body' => $fetchdef->{body},
      'auth' => placed($url, $headers),
      'authorization' => $headers->{'authorization'},
      'values' => join("\n", map { defined $_ ? "$_" : '' } values %$headers),
      'headers' => { %$headers },
      'redirect' => $fetchdef->{redirect},
      'ctype' => $headers->{'content-type'},
    };

    if ($stub->{istoken}->($url)) {
      return ({
        'status' => 401, 'statusText' => 'ERR', 'headers' => {},
        'json' => sub { { 'error' => 'nope' } }, 'body' => '{}',
      }, undef) if $opt{tokenfails};

      # Past `tokenok` refreshes the token endpoint answers 500.
      return ({
        'status' => 500, 'statusText' => 'ERR', 'headers' => {},
        'json' => sub { {} }, 'body' => '{}',
      }, undef) if defined $opt{tokenok} && $opt{tokenok} <= $stub->{issued};

      my $i = $stub->{issued};
      $i = $#tokens if $i > $#tokens;
      $stub->{issued}++;
      my $body = { $respfield => $tokens[$i] };
      $body->{expires_in} = $opt{expires} if defined $opt{expires};
      return ({
        'status' => 200, 'statusText' => 'OK', 'headers' => {},
        'json' => sub { $body }, 'body' => '{}',
      }, undef);
    }

    $stub->{apicall}++;
    my $ai = $stub->{apicall};
    $ai = $#apistatus if $ai > $#apistatus;
    my $status = $apistatus[$ai];
    return ({
      'status' => $status, 'statusText' => ($status < 400 ? 'OK' : 'ERR'),
      'headers' => {},
      'json' => sub { { 'ok' => ($status < 400 ? 1 : 0) } },
      'body' => '{}',
    }, undef);
  };

  return $stub;
}


# Only the calls that went to the API, and only those that went to the
# token endpoint.
sub api_calls {
  my ($stub) = @_;
  return [grep { !$stub->{istoken}->($_->{url}) } @{ $stub->{calls} }];
}

sub token_calls {
  my ($stub) = @_;
  return [grep { $stub->{istoken}->($_->{url}) } @{ $stub->{calls} }];
}


# What went out, for a failure message that names the leak rather than
# just its count.
sub wire {
  my ($stub) = @_;
  return join(', ', map {
    $_->{url} . ' auth=' . (defined $_->{auth} ? $_->{auth} : '(none)')
  } @{ $stub->{calls} });
}


# Options at this SDK's paths. Where the API's scheme signs, each client is
# pinned to one placing a key.
sub keyed {
  my ($opts) = @_;
  my $placed = ProjectNameTestRunner::at_path($opts);
  return ProjectNameTestRunner::keyed($placed) // $placed;
}

my $KEYLESS = !defined ProjectNameTestRunner::keyed({});


# The scheme these clients use, the option it reads its credential from, and
# the variable an env provider finds it in.
my $SCHEME = $KEYLESS ? undef : ProjectNameTestRunner::scheme_of(keyed({}));
my $CREDID = (ProjectNameTestRunner::slot_ids($SCHEME))[0] // 'apikey';
my $CREDKEY = uc join('_', split /\./, $CREDID);
my $CREDENV = $ENVPREFIX . $CREDKEY;

# The credential at its option, for the scheme these clients use.
sub cred {
  my ($value, $second) = @_;
  return ProjectNameTestRunner::credential($value, $second, $SCHEME);
}

sub cred_option {
  my ($sdk) = @_;
  return ProjectNameTestRunner::walk($sdk->options, ProjectNameTestRunner::path_of($CREDID));
}


# Where the credential travels, as the scheme places it.
my $CREDIN = do {
  my $in = 'HASH' eq ref $SCHEME && 'HASH' eq ref $SCHEME->{auth} ? $SCHEME->{auth}{in} : undef;
  defined $in && !ref $in && '' ne $in ? "$in" : 'header';
};


# The name it travels under: the DEFAULT client's auth.name, a header's
# lower-cased as prepare_auth sends it. Read from a default client because a
# test's auth switched off leaves no name to read.
my $CREDNAME = do {
  my $auth = ProjectNameTestRunner::at_home(
    ProjectNameSDK->test(undef, keyed({}))->options)->{auth};
  my $name = 'HASH' eq ref $auth ? $auth->{name} : undef;
  !defined $name || ref $name || '' eq $name ? 'authorization'
    : 'header' eq $CREDIN ? lc $name : "$name";
};

my $CREDPLACE = 'header' eq $CREDIN ? 'Authorization header' : "$CREDIN $CREDNAME";


sub unescape {
  my ($s) = @_;
  $s =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
  return $s;
}


# The credential a request carries where the scheme places it, undef where it
# carries none. A second copy reads as both, joined, so a request still
# holding the refused one fails.
sub placed {
  my ($url, $headers) = @_;
  $headers = {} unless 'HASH' eq ref $headers;
  my @found;
  if ('query' eq $CREDIN) {
    my (undef, $query) = split /\?/, (defined $url ? "$url" : ''), 2;
    for my $pair (split /&/, $query // '') {
      my ($key, $val) = split /=/, $pair, 2;
      push @found, unescape($val // '') if $CREDNAME eq unescape($key // '');
    }
  }
  elsif ('cookie' eq $CREDIN) {
    for my $piece (split /;/, $headers->{cookie} // '') {
      (my $cookie = $piece) =~ s/^\s+|\s+$//g;
      my ($key, $val) = split /=/, $cookie, 2;
      push @found, $val // '' if $CREDNAME eq ($key // '');
    }
  }
  elsif (defined $headers->{$CREDNAME}) {
    push @found, $headers->{$CREDNAME};
  }
  return @found ? join(', ', @found) : undef;
}


# The form prepare_auth writes, from the DEFAULT client's auth: under Basic
# the token is the key half of the encoded pair, and a prefix is
# space-joined. The query and the cookie take the key as it is.
my $CREDFORM = do {
  my $auth = 'header' eq $CREDIN ? ProjectNameTestRunner::at_home(
    ProjectNameSDK->test(undef, keyed({}))->options)->{auth} : {};
  $auth = {} unless 'HASH' eq ref $auth;
  my $prefix = $auth->{prefix};
  { 'prefix' => (defined $prefix && !ref $prefix ? "$prefix" : ''),
    'basic' => 'HASH' eq ref $SCHEME && 'basic' eq ($SCHEME->{kind} // '') ? 1 : 0 };
};


# The header value prepare_auth writes for a token.
sub credential {
  my ($token, $secret) = @_;
  $secret = '' unless defined $secret;
  my $value = $CREDFORM->{basic}
    ? MIME::Base64::encode_base64("$token:$secret", '') : $token;
  return '' eq $CREDFORM->{prefix} ? $value : "$CREDFORM->{prefix} $value";
}


sub credential_is {
  my ($header, $token, $label, $secret) = @_;
  is($header, credential($token, $secret),
    ($label || 'credential') . ": expected the $CREDPLACE to carry $token");
}


sub no_credential {
  my ($header, $label) = @_;
  ok(!defined $header,
    ($label || 'credential') . ": expected NO $CREDPLACE, got: "
      . (defined $header ? "'$header'" : '(none)'));
}


# A LIVE client. `allow.op` is named explicitly: a project that narrows
# the default set would otherwise turn these into a false RED (the control
# leg refused before it reached the transport), and the rule under test
# lives at the transport, downstream of the allow gate either way.
sub live_sdk {
  my ($stub, $opts) = @_;
  my %o = %{ $opts || {} };
  $o{base} = $RAWBASE unless exists $o{base};
  $o{allow} = { 'op' => [qw(direct graphql list load create update patch remove)] }
    unless exists $o{allow};
  $o{system} = { 'fetch' => $stub->{fetch} };
  return ProjectNameTestRunner::extended_client(keyed(\%o));
}


sub secrets_sdk {
  my ($stub, $sopts, $extra) = @_;
  my %o = %{ $extra || {} };
  $o{feature} = { 'secrets' => { 'active' => 1, %$sopts } };
  return live_sdk($stub, \%o);
}


# Options with the feature off, whatever the project's model says.
sub inactive {
  my ($opts) = @_;
  return { %{ $opts || {} }, 'feature' => { 'secrets' => { 'active' => 0 } } };
}


# An env chain, the shape most of these tests use.
sub envchain {
  my (%extra) = @_;
  return { 'providers' => [{ 'kind' => 'env', 'prefix' => $ENVPREFIX }], %extra };
}


my $BROKEN = {
  'lookup' => sub { die "vault unreachable\n" },
  'describe' => sub { 'broken:test' },
};

my $WORKING = {
  'lookup' => sub { my ($n) = @_; return $CREDID eq $n ? 'RAWKEY01' : undef },
  'describe' => sub { 'working:test' },
};


# Runs the calls that can reach the API until `$stop` holds, and returns
# whether the last one answered, and what it died with. The calls are read off
# the SDK's own config rather than named: this file is a TEMPLATE and no
# project's entity names are known here.
sub drive_until {
  my ($sdk, $what, $stop) = @_;
  for my $call (ProjectNameTestRunner::calls($sdk)) {
    my $out = eval { $call->(); 1 };
    my $err = "$@";
    return ($out, $err) if $stop->();
  }
  fail("no entity operation $what - nothing to assert on");
  return (1, '');
}


sub clear_env {
  delete $ENV{$CREDENV};
  delete $ENV{$ENVPREFIX . 'API_TOKEN'};
  delete $ENV{$ENVPREFIX . 'REFRESH_TOKEN'};
}


# --- Auth off ---------------------------------------------------------------

# Off by the config where it declares no auth, else by the auth.active option:
# either way the feature places no credential, refreshes no token and retries
# nothing.
sub auth_off {
  my ($by, %off) = @_;
  my @secrets = ('OFFKEY01', 'OFFKEY02', 'OFFREFRESH01', 'ACCESS01');
  my $carries = sub {
    my ($call) = @_;
    return 1 if defined $call->{auth};
    return scalar grep { 0 <= index("$call->{url}\n$call->{values}", $_) } @secrets;
  };
  my @sent;
  my $refreshed = 0;
  my $unnamed = 0;

  # An unnamed exchange names its secret as with auth on, by the scheme's
  # credential option, or not at all where the API declares no scheme.
  my @scenarios = (
    ['a key the chain resolves', { $CREDKEY => 'OFFKEY01' }, {}, envchain(), [200]],
    ['an explicit credential', {}, ProjectNameTestRunner::credential('OFFKEY02'), envchain(), [200]],
    ['a refusal', { 'REFRESH_TOKEN' => 'OFFREFRESH01' }, {},
      envchain('name' => 'refresh_token', 'exchange' => { 'active' => 1 }), [401]],
    ['an unnamed refresh exchange', {}, { 'refresh' => 'OFFREFRESH01' },
      envchain('exchange' => { 'active' => 1 }), [401]],
    ['an unnamed client credentials exchange', {},
      { 'client' => { 'id' => 'OFFKEY01', 'secret' => 'OFFKEY02' } },
      envchain('exchange' => { 'active' => 1, 'grant' => 'client_credentials' }), [401]],
  );

  for my $scenario (@scenarios) {
    my ($what, $env, $extra, $sopts, $apistatus) = @$scenario;
    clear_env();
    $ENV{$ENVPREFIX . $_} = $env->{$_} for keys %$env;

    my $stub = counting_fetch('apistatus' => $apistatus);
    my $sdk = secrets_sdk($stub, $sopts, { %$extra, %off, 'base' => $XBASE });
    $sdk->direct({ 'path' => '/thing' });

    my $api = api_calls($stub);
    is(scalar @$api, 1, "auth off: $what: one request, not retried");
    is(scalar @{ token_calls($stub) }, 0, "auth off: $what: no token refreshed");
    ok(!$carries->($api->[0]), "auth off: $what: no credential sent");
    is($sdk->{_secrets}->credential, '', "auth off: $what: nothing resolved");

    push @sent, @$api;
    $refreshed += scalar @{ token_calls($stub) };
    $unnamed++ if 0 == index($what, 'an unnamed');
  }
  clear_env();

  print STDERR "secrets: auth off by $by: " . scalar(@sent) . ' request(s), '
    . scalar(grep { $carries->($_) } @sent) . " credential(s), $refreshed token(s)\n";
  print STDERR "secrets: auth off with an unnamed exchange: $unnamed client(s) built\n";
}


# Read from the config, never from a probe: an SDK whose config declares no
# auth places no credential, and the tests below assert on the one it places.
if (!exists ProjectNameTestRunner::at_home(ProjectNameConfig::make_config()->{options} // {})->{auth}) {
  auth_off('config');
  SKIP: {
    skip("this SDK's config declares no auth, so it places no credential", 1);
  }
  done_testing;
  exit 0;
}

if ($KEYLESS) {
  auth_off('option', 'auth' => { 'active' => 0 });
  SKIP: {
    skip(ProjectNameTestRunner::UNKEYED(), 1);
  }
  done_testing;
  exit 0;
}


# --- Inactive: the feature costs nothing -----------------------------------

{
  clear_env();

  my $stub = counting_fetch();
  my $sdk = live_sdk($stub, inactive(cred('OPTKEY01', 'PASS01')));
  $sdk->direct({ 'path' => '/thing' });

  is($stub->{sent}, 1, 'inactive: the request went out');
  credential_is($stub->{calls}[0]{auth}, 'OPTKEY01',
    'inactive: the credential option behaves exactly as before', 'PASS01');

  # No feature, no instance: the accessor is the only way in.
  is($sdk->secrets, undef, 'inactive: no live sekreto');
}

{
  my $stub = counting_fetch();
  my $sdk = live_sdk($stub, inactive({ 'auth' => { 'active' => 0 } }));
  $sdk->direct({ 'path' => '/thing' });

  is($stub->{sent}, 1, 'inactive: the request went out');
  no_credential($stub->{calls}[0]{auth}, 'inactive: no credential option, no header');
}


# --- Active: where the credential comes from -------------------------------

{
  clear_env();
  $ENV{$CREDENV} = 'ENVKEY01';

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, envchain(), cred('OPTKEY01'));
  $sdk->direct({ 'path' => '/thing' });

  credential_is($stub->{calls}[0]{auth}, 'OPTKEY01',
    'active: the credential option still wins over the chain');

  # The explicit option is a real store, not a special case: a directed
  # read names it like any other.
  is($sdk->secrets->getfrom('options', $CREDID), 'OPTKEY01',
    'active: the explicit credential is the `options` store');
}

# The three ways a credential can be "not given", pinned together because
# they are easy to conflate and only one of them is a suppression. Omitted
# and explicit-empty both defer to the chain, deliberately.
{
  clear_env();
  $ENV{$CREDENV} = 'ENVKEY01';

  my $stub = counting_fetch();
  secrets_sdk($stub, envchain())->direct({ 'path' => '/thing' });
  credential_is($stub->{calls}[0]{auth}, 'ENVKEY01',
    'active: an OMITTED credential defers to the chain');

  my $stub2 = counting_fetch();
  secrets_sdk($stub2, envchain(), cred(''))->direct({ 'path' => '/thing' });
  credential_is($stub2->{calls}[0]{auth}, 'ENVKEY01',
    'active: an explicitly EMPTY credential also defers to the chain');
}

{
  clear_env();
  $ENV{$CREDENV} = 'ENVKEY03';

  my $stub = counting_fetch();
  secrets_sdk($stub, envchain(), cred(undef, 'PASS01'))->direct({ 'path' => '/thing' });
  credential_is($stub->{calls}[0]{auth}, 'ENVKEY03',
    'active: a resolved key is placed as prepare_auth places it, the secret kept', 'PASS01');
}

# THE PERL SPELLING OF A CUSTOM PROVIDER IS A MAP OF CALLABLES.
#
# make_options deep-clones the option tree, and Voxgig::Struct::clone
# UNBLESSES objects while preserving coderefs - so the ts contract
# ("custom provider objects are accepted verbatim") cannot hold here: a
# blessed provider arrives at the feature as a plain hash with no methods.
# A map of callables is what survives, and it is what the docs use.
{
  clear_env();

  my @asked;
  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, {
    'providers' => [{
      'lookup' => sub { push @asked, $_[0]; return $CREDID eq $_[0] ? 'CUSTOM01' : undef },
      'describe' => sub { 'custom:test' },
    }],
  });
  $sdk->direct({ 'path' => '/thing' });

  credential_is($stub->{calls}[0]{auth}, 'CUSTOM01',
    'active: a map of callables is a provider');
  is_deeply(\@asked, [ProjectNameTestRunner::slot_ids($SCHEME)],
    'active: the custom provider was asked for each of the scheme\'s records once');
}

# ...and a map that is NEITHER a spec NOR a provider is refused by name,
# rather than failing deep inside the plugin host with an unrelated
# message. This is the shape a caller gets by passing a blessed provider
# object, which the option clone flattens.
{
  clear_env();

  my $stub = counting_fetch();
  my $res = secrets_sdk($stub, { 'providers' => [{ 'notaprovider' => 1 }] })
    ->direct({ 'path' => '/thing' });

  is($stub->{sent}, 0,
    'active: a malformed provider must not send an unauthenticated request,'
      . ' but one reached the transport: ' . wire($stub));
  is($res->{ok}, 0, 'active: a malformed provider fails the request');
  like("$res->{err}", qr/blessed provider object cannot survive/,
    'active: the refusal names the shape problem');
}

{
  clear_env();

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, envchain());
  my $res = $sdk->direct({ 'path' => '/thing' });

  is($stub->{sent}, 1, 'active: a miss everywhere still sends the request');
  no_credential($stub->{calls}[0]{auth},
    'active: a miss everywhere leaves the header off');
  is($res->{ok}, 1, 'active: the request succeeded unauthenticated');
  my $given = cred_option($sdk);
  ok(!defined $given || '' eq $given,
    'active: nothing was written into the credential option: ' . ($given // '(none)'));
}


# --- FAIL CLOSED -----------------------------------------------------------
#
# sekreto's miss-vs-error invariant: a MISS falls through to the next
# provider, an ERROR does not. A broken vault must never degrade into an
# unauthenticated request.

{
  clear_env();

  # THE RULE, asserted first so a regression reports the leak itself.
  my $stub = counting_fetch();
  my $res = secrets_sdk($stub, { 'providers' => [$BROKEN] })
    ->direct({ 'path' => '/thing' });

  is($stub->{sent}, 0,
    'direct: a request must not go out unauthenticated because a provider'
      . ' broke, but one reached the transport: ' . wire($stub));
  is($res->{ok}, 0, 'direct: the operation failed');
  like("$res->{err}", qr/vault unreachable/,
    "direct: the failure carries the PROVIDER'S own message");

  # CONTROL, which makes that zero mean REFUSED rather than UNWIRED.
  my $control = counting_fetch();
  my $ok = secrets_sdk($control, { 'providers' => [$WORKING] })
    ->direct({ 'path' => '/thing' });

  is($ok->{ok}, 1, 'direct control: the request succeeded');
  is($control->{sent}, 1,
    'direct control: the request never reached system.fetch, so this test'
      . ' cannot observe a request going out at all');
  credential_is($control->{calls}[0]{auth}, 'RAWKEY01', 'direct control');
}

{
  clear_env();

  my $stub = counting_fetch();
  my $res = secrets_sdk($stub, { 'providers' => [$BROKEN] })
    ->graphql('{ thing }', {});

  is($stub->{sent}, 0,
    'graphql: a request must not go out unauthenticated, but one reached'
      . ' the transport: ' . wire($stub));
  is($res->{ok}, 0, 'graphql: the operation failed');
  like("$res->{err}", qr/vault unreachable/,
    "graphql: the failure carries the PROVIDER'S own message");

  my $control = counting_fetch();
  my $ok = secrets_sdk($control, { 'providers' => [$WORKING] })
    ->graphql('{ thing }', {});

  is($ok->{ok}, 1, 'graphql control: the request succeeded');
  is($control->{sent}, 1,
    'graphql control: the request never reached system.fetch, so this test'
      . ' cannot observe a request going out at all');
  credential_is($control->{calls}[0]{auth}, 'RAWKEY01', 'graphql control');
}

# The ENTITY path, which DOES run feature hooks - so it must fail closed
# for the same reason and by the same rule.
SKIP: {
  clear_env();

  skip(ProjectNameTestRunner::UNCALLED(), 5) unless ProjectNameTestRunner::askable();

  my $stub = counting_fetch();
  my $asked = 0;
  my $broken = { %$BROKEN, 'lookup' => sub { $asked++; return $BROKEN->{lookup}->(@_) } };
  my ($out, $err) = drive_until(secrets_sdk($stub, { 'providers' => [$broken] }),
    'consulted the chain', sub { $asked });

  ok(!$out, 'entity: a broken provider fails the operation');
  like($err, qr/vault unreachable/,
    "entity: the failure carries the PROVIDER'S own message");
  is($stub->{sent}, 0,
    'entity: a request must not go out unauthenticated because a provider'
      . ' broke, but one reached the transport: ' . wire($stub));

  my $control = counting_fetch();
  drive_until(secrets_sdk($control, { 'providers' => [$WORKING] }),
    'reached the transport', sub { $control->{sent} });

  is($control->{sent}, 1,
    'entity control: the request never reached system.fetch, so this test'
      . ' cannot observe a request going out at all');
  credential_is($control->{calls}[0]{auth}, 'RAWKEY01', 'entity control');
}

# A failure must not be REMEMBERED. Holding one meant a transient vault
# outage poisoned the client permanently: every later operation kept
# failing with the original error long after the vault recovered.
{
  clear_env();

  my $calls = 0;
  my $flaky = {
    'lookup' => sub {
      $calls++;
      die "vault unreachable\n" if 1 == $calls;
      return $CREDID eq $_[0] ? 'RECOVERED01' : undef;
    },
    'describe' => sub { 'flaky:test' },
  };

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, { 'providers' => [$flaky] });

  my $first = $sdk->direct({ 'path' => '/thing' });
  is($first->{ok}, 0, 'recovery: the first attempt surfaces the outage');
  is($stub->{sent}, 0, 'recovery: nothing went out during the outage');

  my $second = $sdk->direct({ 'path' => '/thing' });
  is($second->{ok}, 1, 'recovery: the second attempt recovers');
  is($stub->{sent}, 1, 'recovery: exactly one request went out');
  credential_is($stub->{calls}[0]{auth}, 'RECOVERED01',
    'recovery: the FRESH credential, never the stale one and never nothing');
}


# --- auth switched off suppresses -----------------------------------------
#
# `auth.active` false is the documented way to disable auth outright, and
# prepare_auth honours it before it ever reads the credential. The transport
# seam has to honour it too, or the feature would put back exactly the
# credential the caller withheld.

{
  clear_env();
  $ENV{$CREDENV} = 'ENVKEY01';

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, envchain(), { 'auth' => { 'active' => 0 } });
  $sdk->direct({ 'path' => '/thing' });

  is($stub->{sent}, 1, 'auth off: the request still goes out');
  no_credential($stub->{calls}[0]{auth},
    'auth switched off suppresses the credential, chain or no chain');

  # The switch survives option validation.
  ok(ProjectNameHelpers::is_false(ProjectNameTestRunner::at_home($sdk->options)->{auth}{active}),
    'auth off survives validate');
}

{
  clear_env();

  my $stub = counting_fetch();
  secrets_sdk($stub, envchain(), { %{ cred('OPTKEY01') }, 'auth' => { 'active' => 0 } })
    ->direct({ 'path' => '/thing' });

  no_credential($stub->{calls}[0]{auth},
    'auth switched off suppresses an EXPLICIT credential too');
}


# --- cache -----------------------------------------------------------------

# A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this feature
# used to override from the layer above.
#
# DEFAULT caching here, which is the whole point: `cache: true` is about
# holding a HIT (the block after next pins that half), and keeping the
# settled resolution after a miss meant the chain was never asked again for
# the life of the client. A secret provisioned after startup (a mounted
# file, a vault policy granted a minute late) was invisible forever.
{
  clear_env();

  my $calls = 0;
  my $present = 0;
  my $late = {
    'lookup' => sub {
      return undef unless $CREDID eq $_[0];
      $calls++;
      return $present ? 'LATEKEY01' : undef;
    },
    'describe' => sub { 'late:test' },
  };

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, { 'providers' => [$late] });

  $sdk->direct({ 'path' => '/one' });
  no_credential($stub->{calls}[0]{auth},
    'the chain has nothing yet, so no credential should go out');

  my $asked = $calls;
  ok(0 < $asked, 'the chain was asked at least once');

  # The secret is provisioned while the client is live.
  $present = 1;

  $sdk->direct({ 'path' => '/two' });

  ok($asked < $calls,
    'the MISS was cached: a secret that appears later can never be picked up');
  credential_is($stub->{calls}[1]{auth}, 'LATEKEY01', 'the late secret goes out');
}


{
  clear_env();

  my $calls = 0;
  my $counting = {
    'lookup' => sub { return $CREDID eq $_[0] ? 'KEY' . (++$calls) : undef },
    'describe' => sub { 'counting:test' },
  };

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, { 'cache' => 0, 'providers' => [$counting] });
  $sdk->direct({ 'path' => '/one' });
  $sdk->direct({ 'path' => '/two' });

  is(scalar @{ $stub->{calls} }, 2, 'cache off: two requests');
  credential_is($stub->{calls}[0]{auth}, 'KEY1', 'cache off: first');
  credential_is($stub->{calls}[1]{auth}, 'KEY2',
    'cache false asks the chain on every request');
}

{
  clear_env();

  my $calls = 0;
  my $counting = {
    'lookup' => sub { return $CREDID eq $_[0] ? 'KEY' . (++$calls) : undef },
    'describe' => sub { 'counting:test' },
  };

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, { 'providers' => [$counting] });
  $sdk->direct({ 'path' => '/one' });
  $sdk->direct({ 'path' => '/two' });

  is($calls, 1, 'cache on: a cached success asks the chain once');
  credential_is($stub->{calls}[1]{auth}, 'KEY1', 'cache on: same credential');
}

# An UNCACHED miss after an earlier hit is a REVOCATION: the chain now
# says no provider has the secret, so the resolved value must not keep
# going out on the wire.
{
  clear_env();

  my $calls = 0;
  my $revoking = {
    'lookup' => sub { $calls++; return 1 == $calls ? 'BEFORE01' : undef },
    'describe' => sub { 'revoking:test' },
  };

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, { 'cache' => 0, 'providers' => [$revoking] });
  $sdk->direct({ 'path' => '/one' });
  $sdk->direct({ 'path' => '/two' });

  credential_is($stub->{calls}[0]{auth}, 'BEFORE01', 'revocation: before');
  no_credential($stub->{calls}[1]{auth},
    'an uncached miss after a hit RETRACTS the credential');
}

# ...and an explicit credential OPTION is never lost that way: it seats FIRST
# in the chain as a memory provider, so the chain HITS while one is set.
{
  clear_env();

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub,
    { 'cache' => 0, 'providers' => [{
      'lookup' => sub { undef }, 'describe' => sub { 'empty:test' } }] },
    cred('OPTKEY01'));
  $sdk->direct({ 'path' => '/one' });
  $sdk->direct({ 'path' => '/two' });

  credential_is($stub->{calls}[1]{auth}, 'OPTKEY01',
    'an explicit credential is never retracted by an uncached miss');
}


# --- the secret name, and the live Sekreto ---------------------------------

{
  clear_env();
  $ENV{$ENVPREFIX . 'API_TOKEN'} = 'TOKKEY01';

  my $stub = counting_fetch();
  secrets_sdk($stub, envchain('name' => 'api.token'))->direct({ 'path' => '/t' });
  credential_is($stub->{calls}[0]{auth}, 'TOKKEY01',
    'the secret name is configurable');
  clear_env();
}

{
  clear_env();

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, {
    'providers' => [{ 'kind' => 'memory', 'values' => { 'DB_PASSWORD' => 'dbpass01' } }],
  });

  my $secrets = $sdk->secrets;
  ok(defined $secrets, 'the live sekreto is reachable through the accessor');
  is($secrets->get('db.password'), 'dbpass01',
    'sekreto is live for arbitrary secrets');
  is($secrets->redactall('the password is dbpass01, keep it safe'),
    'the password is [redacted], keep it safe',
    'sekreto is live for redaction');
}

# THE PROVIDER VOCABULARY IS NON-EMPTY.
#
# Construction is where an unknown kind is refused, so the Sekreto being
# built at all IS the regression check: if Config emitted no
# FEATURE_PLUGINS table (or the feature failed to read it), the chain
# below is refused and the request never goes out. The `options` store comes
# FIRST and holds every record the set asks for, so sekreto's first-hit rule
# answers from it and the vault is never contacted - the kind has to be
# DECLARABLE, not reachable.
#
# Conditional on the module being present, because this file ships to
# projects that select the feature without the `vault` plugin group.
SKIP: {
  clear_env();

  my $vaultmod = "$FindBin::Bin/../../../feature/secrets/plugins/Voxgig/Sekreto/Plugins/Hashicorp.pm";
  skip('no vault plugin group in this project', 2) unless -f $vaultmod;

  my (undef, @rest) = ProjectNameTestRunner::slot_ids($SCHEME);
  my @ids = ($CREDID, @rest);
  my %held = map { (uc(join('_', split /\./, $ids[$_])) => 'VOCAB0' . ($_ + 1)) } 0 .. $#ids;
  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, {
    'providers' => [
      { 'kind' => 'memory', 'values' => \%held },
      { 'kind' => 'hashicorp', 'addr' => 'https://vault.test', 'token' => 'x' },
    ],
  });
  my $res = $sdk->direct({ 'path' => '/thing' });

  is($res->{ok}, 1, 'vocabulary: a selected plugin kind is declarable');
  credential_is($stub->{calls}[0]{auth}, 'VOCAB01', 'vocabulary', 1 < @ids ? 'VOCAB02' : undef);
}

# FEATURE ORDER decides wrapper nesting. Main adds features in the
# table's featureorder - test first, then sorted - so `secrets` lands
# after retry/cache/ratelimit and sits OUTSIDE them: one credential
# injection, retried underneath. That is correct, but it is an emergent
# property of alphabetical ordering rather than a declaration, so pin it.
{
  clear_env();

  my $stub = counting_fetch();
  my $sdk = secrets_sdk($stub, { 'providers' => [$WORKING] });
  my $order = ProjectNameOption::option($sdk->{_rootctx},
    $ProjectNameOption::DERIVED{featureorder});
  $order = [] unless Voxgig::Struct::islist($order);

  my ($si) = grep { 'secrets' eq $order->[$_] } 0 .. $#$order;
  ok(defined $si, 'secrets is in the resolved feature order');

  my @transport = grep { defined }
    map { my $n = $_; (grep { $n eq $order->[$_] } 0 .. $#$order)[0] }
    qw(retry cache ratelimit netsim proxy);
  my $late = 1;
  for my $i (@transport) {
    $late = 0 if $i > $si;
  }
  ok($late, 'secrets is added after the transport features above,'
    . ' so one credential injection serves every attempt');
}


# --- ACCESS-TOKEN EXCHANGE -------------------------------------------------
#
# What the chain resolves is a REFRESH token, which is POSTed to a token
# endpoint for a short-lived ACCESS token; the access token is what the
# Authorization header carries; and when the API answers 401 the client
# refreshes it and tries the same request again, once.

sub exchange_sdk {
  my ($stub, $x, $extra) = @_;
  my %o = %{ $extra || {} };
  $o{base} = $XBASE;
  return secrets_sdk($stub, {
    'name' => 'refresh_token',
    'providers' => [{ 'kind' => 'env', 'prefix' => $ENVPREFIX }],
    'exchange' => { 'active' => 1, %{ $x || {} } },
  }, \%o);
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stub = counting_fetch();
  exchange_sdk($stub)->direct({ 'path' => '/thing' });

  is(scalar @{ token_calls($stub) }, 1, 'exchange: exactly one refresh');
  is_deeply(Voxgig::Struct::parse_json(token_calls($stub)->[0]{body}),
    { 'refresh_token' => 'REFRESH01' },
    'exchange: the refresh token is sent in the request field');
  is(token_calls($stub)->[0]{body}, '{"refresh_token":"REFRESH01"}',
    'exchange: the body has no indentation');
  is(token_calls($stub)->[0]{redirect}, 'manual',
    'exchange: system.fetch is asked to follow no redirect');
  is(scalar @{ api_calls($stub) }, 1, 'exchange: one API call');
  credential_is(api_calls($stub)->[0]{auth}, 'ACCESS01',
    'exchange: the request carries the access token');
}

# The body is MARSHALLED, not concatenated: a refresh token carrying a
# quote, backslash or newline must arrive as that literal value.
{
  clear_env();
  my $nasty = qq{a"b\\c\nd};
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = $nasty;

  my $stub = counting_fetch();
  exchange_sdk($stub)->direct({ 'path' => '/thing' });

  is_deeply(Voxgig::Struct::parse_json(token_calls($stub)->[0]{body}),
    { 'refresh_token' => $nasty },
    'exchange: the request body is marshalled, not concatenated');
  clear_env();
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'FROMCHAIN';

  my $stub = counting_fetch();
  # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
  exchange_sdk($stub, { 'url' => "$XBASE/auth/token" }, { 'refresh' => 'EXPLICIT01' })
    ->direct({ 'path' => '/thing' });

  is_deeply(Voxgig::Struct::parse_json(token_calls($stub)->[0]{body}),
    { 'refresh_token' => 'EXPLICIT01' },
    'exchange: an explicit refresh option wins over the chain');
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stub = counting_fetch();
  my $sdk = exchange_sdk($stub);
  $sdk->direct({ 'path' => '/one' });
  $sdk->direct({ 'path' => '/two' });
  $sdk->direct({ 'path' => '/three' });

  is(scalar @{ token_calls($stub) }, 1,
    'exchange: a token still working must not be refreshed');
  is(scalar @{ api_calls($stub) }, 3, 'exchange: one refresh serves many');
}

# The refresh grant renews a token past its expires_in before it is sent, as
# the client grant does, and keeps one still in its life.
{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stub = counting_fetch('expires' => 3600);
  my $sdk = exchange_sdk($stub);
  $sdk->direct({ 'path' => '/one' });
  $sdk->direct({ 'path' => '/two' });
  is(scalar @{ token_calls($stub) }, 1,
    'exchange: a token still in its life is not refreshed');

  $stub = counting_fetch('expires' => 1);
  $sdk = exchange_sdk($stub);
  $sdk->direct({ 'path' => '/one' });
  my $before = scalar @{ token_calls($stub) };
  Time::HiRes::sleep(1.1);
  $sdk->direct({ 'path' => '/two' });
  my $refreshed = scalar @{ token_calls($stub) };
  my $renewed = $refreshed - $before;
  ok($renewed > 0, 'exchange: a token past its expires_in is renewed before it is sent');
  for my $call (@{ token_calls($stub) }) {
    is_deeply(Voxgig::Struct::parse_json($call->{body}), { 'refresh_token' => 'REFRESH01' },
      'exchange: the renewal sends the refresh token');
  }
  is(scalar @{ api_calls($stub) }, 2, 'exchange: the renewal waited for no refusal');
  credential_is(api_calls($stub)->[1]{auth}, "ACCESS0$refreshed",
    'exchange: the renewed token is sent');
  print STDERR "secrets: refresh grant renewed $renewed token(s) on expiry\n";
  clear_env();
}

# An endpoint that takes each refresh token once, and answers with the next.
sub rotating {
  my $stub = counting_fetch('apistatus' => [401, 200, 401, 200, 401, 200]);
  my $out = { %$stub, 'sent' => [], 'takes' => 'REFRESH01' };
  $out->{fetch} = sub {
    my ($url, $fetchdef) = @_;
    my ($res, $err) = $stub->{fetch}->($url, $fetchdef);
    return ($res, $err) unless $stub->{istoken}->($url);
    my $token = Voxgig::Struct::parse_json($fetchdef->{body})->{refresh_token};
    push @{ $out->{sent} }, $token;
    return ({ 'status' => 401, 'statusText' => 'ERR', 'headers' => {},
      'json' => sub { {} }, 'body' => '{}' }, undef) if $token ne $out->{takes};
    $out->{takes} = 'ROTATED0' . @{ $out->{sent} };
    my $body = { %{ $res->{json}->() }, 'refresh_token' => $out->{takes} };
    return ({ %$res, 'json' => sub { $body } }, undef);
  };
  return $out;
}

# A new refresh token an answer gives is the one sent next, until the store
# changes its own.
{
  clear_env();

  my %seen = ('held' => 0, 'uncached' => 0, 'changed' => 0, 'kept' => 0);
  for my $cache (1, 0) {
    $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';
    my $stub = rotating();
    my $sdk = secrets_sdk($stub, envchain('name' => 'refresh_token', 'cache' => $cache,
      'exchange' => { 'active' => 1 }), { 'base' => $XBASE });
    for my $path ('/one', '/two') {
      ok($sdk->direct({ 'path' => $path })->{ok}, "exchange: $path is answered, cache $cache")
        or diag("sent @{ $stub->{sent} }");
    }
    $seen{$cache ? 'held' : 'uncached'} += 2 if is_deeply($stub->{sent},
      ['REFRESH01', 'ROTATED01', 'ROTATED02'],
      "exchange: each new refresh token is the one sent next, cache $cache");
    ok(registered($sdk, $_), "exchange: the clean registry holds $_") for qw(ROTATED01 ROTATED02);

    if (!$cache) {
      $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = $stub->{takes} = 'REFRESH02';
      ok($sdk->direct({ 'path' => '/three' })->{ok}, 'exchange: a changed store is answered')
        or diag("sent @{ $stub->{sent} }");
      $seen{changed}++ if is($stub->{sent}[3], 'REFRESH02',
        'exchange: a refresh token the store changed is the one sent next');
    }
  }
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  # What each kind of request sends next, by what the answer holds.
  for my $kind (
    ['refresh', { 'refresh' => 'NEXT01' }, 'NEXT01'],
    ['refreshToken', { 'refreshToken' => 'NEXT01', 'refresh_token' => 'OTHER01' }, 'NEXT01'],
    ['refreshToken', { 'refresh_token' => 'NEXT01' }, 'NEXT01'],
    ['refresh_token', { 'refresh_token' => '' }, 'REFRESH01'],
    ['api_key', { 'api_key' => 'OTHER01', 'refresh_token' => 'OTHER01' }, 'REFRESH01'],
  ) {
    my ($request, $answer, $next) = @$kind;
    my $stub = counting_fetch('apistatus' => [401, 200]);
    my $fetch = $stub->{fetch};
    $stub->{fetch} = sub {
      my ($res, $err) = $fetch->(@_);
      return ($res, $err) unless $stub->{istoken}->($_[0]);
      my $body = { %{ $res->{json}->() }, %$answer };
      return ({ %$res, 'json' => sub { $body } }, $err);
    };
    exchange_sdk($stub, { 'request' => $request })->direct({ 'path' => '/thing' });
    my $right = is_deeply(
      [map { Voxgig::Struct::parse_json($_->{body}) } @{ token_calls($stub) }],
      [{ $request => 'REFRESH01' }, { $request => $next }],
      "exchange: $request answered " . shown($answer) . " sends $next next");
    $seen{kept}++ if $right && 'REFRESH01' eq $next;
  }

  print STDERR "secrets: rotated refresh tokens: sent next $seen{held} of 2, with cache off "
    . "$seen{uncached} of 2, a changed store's $seen{changed} of 1, another kind's kept "
    . "$seen{kept} of 2\n";
  clear_env();
}

# A call's time limit and a refresh. The endpoint takes each refresh token
# once, and answers its first request after `slow` seconds.
SKIP: {
  skip('this SDK lacks the timeout feature', 12)
    unless ProjectNameConfig::make_config()->{feature}{timeout};

  my $limited = sub {
    my ($ms, $slow, $stub, $exchange) = @_;
    clear_env();
    $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';
    $stub ||= rotating();
    my $fetch = $stub->{fetch};
    $stub->{fetch} = sub {
      my @answer = $fetch->(@_);
      Time::HiRes::sleep($slow) if 1 == @{ token_calls($stub) } && $_[0] =~ m{/auth/token\z};
      return @answer;
    };
    my $sdk = live_sdk($stub, { 'base' => $XBASE, 'feature' => {
      'secrets' => { 'active' => 1, %{ envchain('name' => 'refresh_token',
        'exchange' => { 'active' => 1, %{ $exchange || {} } }) } },
      'timeout' => { 'active' => 1, 'ms' => $ms },
    } });
    return ($stub, sub { $sdk->direct({ 'path' => '/thing' }) });
  };

  # Passing as the refresh runs, it ends the call once the refresh has ended,
  # and the refresh token the answer gives is the one sent next.
  my ($stub, $call) = $limited->(200, 0.4);
  my $stopped = $call->();
  like("$stopped->{err}", qr/timeout of 200ms/, 'exchange: a refresh past the limit ends its call');
  is(scalar @{ api_calls($stub) }, 0, 'exchange: and the call sends no request');
  my $after = $call->();
  ok($after->{ok}, 'exchange: the call after it is answered') or diag("sent @{ $stub->{sent} }");
  is_deeply($stub->{sent}, ['REFRESH01', 'ROTATED01'],
    'exchange: the refresh token its answer gave is the one sent next');
  print STDERR 'secrets: stopped: ' . ($after->{ok} ? 1 : 0) . " of 1 requests answered after a call's "
    . 'limit stopped it refreshing, ' . @{ $stub->{sent} } . " refresh token(s) sent once each\n";

  # A refresh its endpoint never answers ends at a limit of its own.
  local $ProjectNameSecretsFeature::REFRESH_LIMIT = 0.2;
  ($stub, $call) = $limited->(50, 60);
  my $began = Time::HiRes::time();
  my $unanswered = $call->();
  my $took = Time::HiRes::time() - $began;
  my $ended = ok(!$unanswered->{ok} && 0.2 <= $took && $took < 5,
    "exchange: a refresh without an answer ends: $took seconds for 0.2") || 0;
  print STDERR 'secrets: unanswered: ' . $ended
    . " of 1 requests ended with a refresh that got no answer\n";
  is(scalar @{ api_calls($stub) }, 0, 'exchange: and the call sends no request without a token');

  # A call that has longer gives its refresh as long.
  ($stub, $call) = $limited->(5000, 0.5);
  $after = $call->();
  ok($after->{ok}, 'exchange: a refresh has the time of its call') or diag("$after->{err}");
  is_deeply($stub->{sent}, ['REFRESH01', 'ROTATED01'], 'exchange: whose answer is not lost');

  # The limit waits for a token of the client's own too, and then holds.
  $ProjectNameSecretsFeature::REFRESH_LIMIT = 5;
  ($stub, $call) = $limited->(200, 0.4, counting_fetch(), { 'grant' => 'client_credentials' });
  local $ENV{$ENVPREFIX . 'CLIENT_ID'} = 'CLIENT01';
  local $ENV{$ENVPREFIX . 'CLIENT_SECRET'} = 'SECRET01';
  $stopped = $call->();
  like("$stopped->{err}", qr/timeout of 200ms/, 'exchange: a client grant past the limit ends its call');
  is(scalar @{ api_calls($stub) }, 0, 'exchange: which sends no request');
  $after = $call->();
  ok($after->{ok}, 'exchange: the call after it is answered') or diag("$after->{err}");
  is(scalar @{ token_calls($stub) }, 1, 'exchange: with the token that was refreshed');
  clear_env();
}

# exchange.url is the token endpoint and path is not read, and a client cannot
# be built with a url that is not absolute http(s).
{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $url = 'https://auth.example.com/auth/token';
  my $stub = counting_fetch();
  exchange_sdk($stub, { 'url' => $url, 'path' => 'not/here' })->direct({ 'path' => '/thing' });

  is_deeply([map { $_->{url} } @{ token_calls($stub) }], [$url],
    'exchange: exchange.url is the token endpoint');
  is(scalar @{ api_calls($stub) }, 1, 'exchange: one API call under exchange.url');
  like(api_calls($stub)->[0]{url}, qr{\A\Q$XBASE\E/}, 'exchange: the API stays on the base');
  credential_is(api_calls($stub)->[0]{auth}, 'ACCESS01',
    'exchange: the token refreshed at exchange.url is sent');

  my $refused = 0;
  for my $bad ('auth/token', '/auth/token', 'ftp://auth.example.com/token', 'https://',
    'auth.example.com/token', 'http://?x') {
    my $built = eval { exchange_sdk(counting_fetch(), { 'url' => $bad }); 1 };
    my $message = $built ? '' : "$@";
    ok(0 <= index($message, 'feature.secrets') && 0 <= index($message, "url:$bad"),
      "exchange: construction refuses exchange.url $bad")
      or diag($message);
    $refused++;
  }

  print STDERR 'secrets: exchange.url refreshed ' . scalar(@{ token_calls($stub) })
    . " token(s) at its endpoint, and construction refused $refused url(s)\n";
  clear_env();
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  # First API call is refused, the retry succeeds.
  my $stub = counting_fetch('apistatus' => [401, 200]);
  my $res = exchange_sdk($stub)->direct({ 'path' => '/thing' });

  is(scalar @{ token_calls($stub) }, 2, 'exchange: a second refresh');
  is(scalar @{ api_calls($stub) }, 2, 'exchange: the request was retried');
  credential_is(api_calls($stub)->[0]{auth}, 'ACCESS01', 'exchange: first try');
  credential_is(api_calls($stub)->[1]{auth}, 'ACCESS02',
    'exchange: the retry carries the NEW token, not the spent one');
  is($res->{ok}, 1, 'exchange: the caller sees the successful retry');
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stub = counting_fetch('apistatus' => [401, 200]);
  exchange_sdk($stub, {}, cred(undef, 'PASS01'))->direct({ 'path' => '/thing' });

  is(scalar @{ api_calls($stub) }, 2, 'exchange: the request was retried');
  credential_is(api_calls($stub)->[0]{auth}, 'ACCESS01', 'exchange: first try, the secret kept',
    'PASS01');
  credential_is(api_calls($stub)->[1]{auth}, 'ACCESS02',
    'exchange: a token refreshed on a refusal is placed as prepare_auth places it', 'PASS01');
}

# Whichever scheme the client chose, the re-placed token is what prepare_auth
# places with it as the credential.
{
  my $where = sub {
    my ($s) = @_;
    ('HASH' eq ref $s && 'HASH' eq ref $s->{auth} ? $s->{auth}{in} : undef) // 'header';
  };
  my $schemes = ProjectNameConfig::make_config()->{schemes} // [];
  my %placing = map { ($_ => 1) } @{ ProjectNameTestRunner::PLACING() };
  my $used = 'HASH' eq ref $SCHEME ? $SCHEME->{name} // '' : '';
  my @auths = ({}, map { +{ 'scheme' => $_->{name} } } grep {
    '' ne ($_->{name} // '') && ($_->{name} // '') ne $used
      && $placing{ $_->{kind} // '' } && $where->($_) eq $where->($schemes->[0])
  } @$schemes);
  my $replaced = 0;
  for my $auth (@auths) {
    clear_env();
    $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

    my ($chosen) = grep { ($auth->{scheme} // '') eq ($_->{name} // '') } @$schemes;
    $chosen //= $SCHEME;
    my %sdkopts = (%{ ProjectNameTestRunner::credential(undef, 'PASS01', $chosen) }, 'auth' => $auth);
    my $stub = counting_fetch('apistatus' => [401, 200]);
    exchange_sdk($stub, {}, { %sdkopts })->direct({ 'path' => '/thing' });

    my $fetchdef = ProjectNameSDK->test(undef, keyed({ %sdkopts,
      %{ ProjectNameTestRunner::credential('ACCESS02', 'PASS01', $chosen) } }))
      ->prepare({ 'path' => '/' });

    my $what = 'exchange: auth ' . join(',', %$auth);
    is(scalar @{ api_calls($stub) }, 2, "$what: the request was retried");
    $replaced++ if is(api_calls($stub)->[1]{auth}, placed($fetchdef->{url}, $fetchdef->{headers}),
      "$what: the re-placed token is what prepare_auth places for the same options");
  }
  print STDERR 'secrets: re-placed ' . scalar(@auths)
    . " refreshed token(s) in the $CREDIN as prepareAuth places one\n" if @auths == $replaced;
}

# A body that is read once goes out again only from a fresh copy; the calls
# after it carry the renewed token either way.
{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stream = sub { my @left = ('FILE'); return sub { shift @left } };
  my $sent = sub {
    my (%given) = @_;
    my $stub = counting_fetch('apistatus' => [401, 200]);
    my @bodies;
    my $sdk = exchange_sdk({ %$stub, 'fetch' => sub {
      my ($url, $fetchdef) = @_;
      if (!$stub->{istoken}->($url)) {
        my $body = exists $fetchdef->{body} ? $fetchdef->{body} : 'none';
        push @bodies, ref $body eq 'CODE' ? $body->() // '' : $body;
      }
      return $stub->{fetch}->($url, $fetchdef);
    } });
    my $fetchdef = { %{ $sdk->prepare({ 'path' => '/thing' }) }, 'method' => 'PUT', %given };
    my $utility = $sdk->get_utility;
    my $ctx = $utility->{make_context}->({ 'opname' => 'direct' }, $sdk->get_root_ctx);
    my ($res, $err) = $utility->{fetcher}->($ctx, $fetchdef->{url}, $fetchdef);
    return ($sdk, $stub, \@bodies, $res, $err);
  };

  my ($sdk, $stub, $bodies, $res, $err) = $sent->('body' => $stream->(), 'reopen' => $stream);
  is($err, undef, 'exchange: a stream with a fresh copy is answered');
  is_deeply([$res->{status}, $bodies, scalar @{ token_calls($stub) }], [200, ['FILE', 'FILE'], 2],
    'exchange: the second request carries the whole stream');
  credential_is(api_calls($stub)->[1]{auth}, 'ACCESS02', 'exchange: with the new token');

  ($sdk, $stub, $bodies, $res, $err) = $sent->('body' => $stream->());
  is_deeply([ref $err ? $err->{code} : undef, $bodies, scalar @{ token_calls($stub) }],
    ['binary_source_spent', ['FILE'], 2], 'exchange: a stream without one is sent once');
  like("$err", qr/\(status 401\)/, 'exchange: the error names the refusal');
  $sdk->direct({ 'path' => '/thing' });
  is(scalar @{ token_calls($stub) }, 2, 'exchange: the next call refreshes no token');
  credential_is(api_calls($stub)->[1]{auth}, 'ACCESS02', 'exchange: and carries the new one');

  ($sdk, $stub, $bodies, $res) = $sent->();
  is_deeply([$res->{status}, $bodies], [200, ['none', 'none']], 'exchange: a request without a body gains none');
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  # Every API call is refused: a second 401 on a token refreshed moments ago
  # is a real failure, and spinning on it would hang instead of failing.
  my $stub = counting_fetch('apistatus' => [401]);
  exchange_sdk($stub)->direct({ 'path' => '/thing' });

  is(scalar @{ api_calls($stub) }, 2, 'exchange: exactly one retry');
  is(scalar @{ token_calls($stub) }, 2, 'exchange: exactly two refreshes');
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stub = counting_fetch('apistatus' => [403]);
  exchange_sdk($stub)->direct({ 'path' => '/thing' });

  is(scalar @{ api_calls($stub) }, 1,
    'exchange: 403 is not in the default statuses');
  is(scalar @{ token_calls($stub) }, 1, 'exchange: no extra refresh');
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stub = counting_fetch('apistatus' => [403, 200]);
  exchange_sdk($stub, { 'statuses' => [403] })->direct({ 'path' => '/thing' });

  is(scalar @{ api_calls($stub) }, 2, 'exchange: statuses is configurable');
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stub = counting_fetch('path' => 'oauth/grant', 'response' => 'token');
  exchange_sdk($stub, {
    'path' => 'oauth/grant', 'request' => 'grant', 'response' => 'token',
  })->direct({ 'path' => '/thing' });

  is(scalar @{ token_calls($stub) }, 1, 'exchange: one refresh');
  like(token_calls($stub)->[0]{url}, qr{\Q$XBASE\E/oauth/grant\z},
    'exchange: the token endpoint is relative to base');
  is_deeply(Voxgig::Struct::parse_json(token_calls($stub)->[0]{body}),
    { 'grant' => 'REFRESH01' }, 'exchange: the request field is configurable');
  credential_is(api_calls($stub)->[0]{auth}, 'ACCESS01',
    'exchange: the response field is configurable');
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  # A caller who already holds an access token should use it; expiry is
  # what moves them onto the exchange, and the API is what says so.
  my $stub = counting_fetch();
  exchange_sdk($stub, {}, cred('HELDTOKEN01'))
    ->direct({ 'path' => '/thing' });

  is(scalar @{ token_calls($stub) }, 0, 'exchange: nothing needed refreshing');
  credential_is(api_calls($stub)->[0]{auth}, 'HELDTOKEN01',
    'exchange: an explicit credential is used before anything is refreshed');
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stub = counting_fetch('apistatus' => [401, 200]);
  exchange_sdk($stub, {}, cred('STALETOKEN01'))
    ->direct({ 'path' => '/thing' });

  credential_is(api_calls($stub)->[0]{auth}, 'STALETOKEN01', 'exchange: stale');
  credential_is(api_calls($stub)->[1]{auth}, 'ACCESS01',
    'exchange: a spent credential falls through to the exchange');
}

{
  clear_env();

  my $stub = counting_fetch();
  my $res = exchange_sdk($stub)->direct({ 'path' => '/thing' });

  is($res->{ok}, 0,
    'exchange: no refresh token anywhere is an ERROR, not an unauthenticated call');
  like("$res->{err}", qr/no refresh token/, 'exchange: the refusal says why');
  is(scalar @{ api_calls($stub) }, 0,
    'exchange: a request must not go out because the chain was empty,'
      . ' but one reached the transport: ' . wire($stub));
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  # The first refresh succeeds; the second (after the 401) does not.
  my $stub = counting_fetch('apistatus' => [401]);
  my $inner = $stub->{fetch};
  my $wrapped = {
    'sent' => 0, 'calls' => $stub->{calls}, 'istoken' => $stub->{istoken},
  };
  $wrapped->{fetch} = sub {
    my ($url, $fetchdef) = @_;
    my ($res, $err) = $inner->($url, $fetchdef);
    if ($stub->{istoken}->($url) && 1 < scalar @{ token_calls($stub) }) {
      return ({ 'status' => 500, 'statusText' => 'ERR', 'headers' => {},
        'json' => sub { {} }, 'body' => '{}' }, undef);
    }
    return ($res, $err);
  };

  my $res = exchange_sdk($wrapped)->direct({ 'path' => '/thing' });

  ok(defined $res, 'exchange: the caller got an answer rather than a hang');
  is(scalar @{ api_calls($stub) }, 1,
    'exchange: no retry after a failed refresh - the API refusal stands');
}

# An answer the exchange or its retry does not hand on is let go once: a
# refusal retried, a refresh refused, a hop followed, an answer beside an
# error. One handed on, or read for its token, is not.
{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $held = sub {
    my ($fetch, $x) = @_;
    my @seen;
    my $counting = sub {
      my ($url, $fetchdef) = @_;
      my ($res, $err) = $fetch->($url, $fetchdef);
      if (ref $res eq 'HASH') {
        my $let = { 'released' => 0 };
        $res = { %$res, 'cancel' => sub { $let->{released}++ } };
        (my $path = $url) =~ s{\A\Q$XBASE\E}{};
        $path =~ s{\?.*\z}{}s;
        push @seen, ["$res->{status} $path", $let];
      }
      return ($res, $err);
    };
    # The project may give every client a prefix, which the paths below leave out.
    exchange_sdk({ 'fetch' => $counting }, $x, { 'path' => { 'prefix' => '' } })
      ->direct({ 'path' => '/thing' });
    return [map { "$_->[0]: $_->[1]{released}" } @seen];
  };

  my $moved = counting_fetch();
  my $beside = counting_fetch();
  my $got = {
    'retried' => $held->(counting_fetch('apistatus' => [401, 200])->{fetch}),
    'refused' => $held->(counting_fetch('apistatus' => [401], 'tokenok' => 1)->{fetch}),
    'moved' => $held->(sub {
      my ($url, $fetchdef) = @_;
      return ({ 'status' => 307, 'statusText' => 'Temporary Redirect',
        'headers' => { 'location' => '/api/moved/token' } }, undef) if $url =~ m{/auth/token\z};
      (my $to = $url) =~ s{/moved/token\z}{/auth/token};
      return $moved->{fetch}->($to, $fetchdef);
    }, { 'redirect' => 'same-origin' }),
    'beside' => $held->(sub {
      my ($url, $fetchdef) = @_;
      my ($res, $err) = $beside->{fetch}->($url, $fetchdef);
      return $url =~ m{/auth/token\z} ? ($res, 'read: connection reset by peer') : ($res, $err);
    }),
  };
  is_deeply($got, {
    'retried' => ['200 /auth/token: 0', '401 /thing: 1', '200 /auth/token: 0', '200 /thing: 0'],
    'refused' => ['200 /auth/token: 0', '401 /thing: 0', '500 /auth/token: 1'],
    'moved' => ['307 /auth/token: 1', '200 /moved/token: 0', '200 /thing: 0'],
    'beside' => ['200 /auth/token: 1'],
  }, 'exchange: an answer the exchange or its retry does not hand on is let go once: '
    . join('; ', map { "$_ [" . join(', ', @{ $got->{$_} }) . ']' } sort keys %$got));
  clear_env();
}

# An exchange answer json() does not read is let go once, its token taken or
# not, and a body that is data is let go to no harm.
{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $answering = sub {
    my ($body, $json) = @_;
    my $stub = counting_fetch();
    my $let = { 'released' => 0 };
    my $fetch = sub {
      my ($url, $fetchdef) = @_;
      my ($res, $err) = $stub->{fetch}->($url, $fetchdef);
      if ($url =~ m{/auth/token\z}) {
        $res = { %$res, 'body' => $body, 'cancel' => sub { $let->{released}++ } };
        delete $res->{json} unless $json;
      }
      return ($res, $err);
    };
    exchange_sdk({ 'fetch' => $fetch })->direct({ 'path' => '/thing' });
    return { 'stub' => $stub, 'let' => $let };
  };

  open(my $reader, '<', \'{}') or die;
  my %shapes = (
    'a reader' => $answering->($reader),
    'data' => $answering->({ 'access_token' => 'ACCESS01' }),
    'read by its json' => $answering->($reader, 1),
  );
  credential_is(api_calls($shapes{data}{stub})->[0]{auth}, 'ACCESS01',
    'exchange: a token in a body that is data');
  my $got = { map { $_ => $shapes{$_}{let}{released} } keys %shapes };
  is_deeply($got, { 'a reader' => 1, 'data' => 1, 'read by its json' => 0 },
    'exchange: an answer json() does not read is let go once: '
    . join(', ', map { "$_ $got->{$_}" } sort keys %$got));
  clear_env();
}

{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  # `auth.active` false is the documented way to send no credential at all. A
  # refusal of a deliberately unauthenticated request is not an expired
  # token: refreshing it and retrying would transmit exactly the credential
  # the caller suppressed.
  my $stub = counting_fetch('apistatus' => [401]);
  exchange_sdk($stub, {}, { 'auth' => { 'active' => 0 } })->direct({ 'path' => '/thing' });

  is(scalar @{ api_calls($stub) }, 1,
    'exchange: a suppressed request must not be retried');
  no_credential(api_calls($stub)->[0]{auth},
    'exchange: no credential may be sent when auth is suppressed');

  # AND NO REFRESH. resolve runs before _with_refresh's suppression check,
  # so the refresh token used to go to the token endpoint in a request body
  # even here. Stopping the retry does not unsend it, and only the token
  # endpoint can see this.
  is(scalar @{ token_calls($stub) }, 0,
    'exchange: auth off suppressed the credential but the refresh token '
      . 'was still POSTed to the exchange endpoint');
}

{
  clear_env();
  $ENV{$CREDENV} = 'PLAINKEY01';

  my $stub = counting_fetch();
  secrets_sdk($stub, envchain())->direct({ 'path' => '/thing' });

  credential_is($stub->{calls}[0]{auth}, 'PLAINKEY01',
    'exchange off leaves the feature exactly as it was');
  clear_env();
}

# TEST MODE REFRESHES NOTHING: the test feature replaces the transport so no
# request leaves the process, and an exchange would be the one HTTP call
# it could not stop.
{
  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01';

  my $stub = counting_fetch();
  my $sdk = ProjectNameSDK->test({}, keyed({
    'base' => $XBASE,
    'system' => { 'fetch' => $stub->{fetch} },
    'feature' => {
      'secrets' => {
        'active' => 1,
        'name' => 'refresh_token',
        'providers' => [{ 'kind' => 'env', 'prefix' => $ENVPREFIX }],
        'exchange' => { 'active' => 1 },
      },
    },
  }));

  my $f = $sdk->{_secrets};
  ok(defined $f, 'test mode: the feature initialised');
  my $err = $f->resolve;
  is($err, undef, 'test mode: resolution needs no token endpoint');
  is(scalar @{ $stub->{calls} }, 0, 'test mode must not do IO');
  # A deterministic placeholder, so offline suites need no configuration.
  is($f->credential, 'test-access_token', 'test mode: a fake access token');
  clear_env();
}

# Real listeners and the SDK's raw HTTP fetch: a stub follows nothing. One
# child per case serves both origins, recording each request, until it is
# told to stop. The exchange itself is only counted.
sub redirect_exchange {
  my ($status, $location, $exchange) = @_;
  require IO::Socket::INET;
  require IO::Select;
  require POSIX;
  my @listen = (LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 5, ReuseAddr => 1);
  my $api = IO::Socket::INET->new(@listen);
  my $other = IO::Socket::INET->new(@listen);
  my $apiport = $api->sockport;
  $location =~ s/OTHER/$other->sockport/e;
  $location =~ s/ORIGIN/$apiport/;
  pipe(my $seen_r, my $seen_w) or return;
  my $pid = fork();
  return unless defined $pid;
  if (0 == $pid) {
    close $seen_r;
    $seen_w->autoflush(1);
    my $select = IO::Select->new($api, $other);
    my @records;
    SERVE: while (my @ready = $select->can_read(20)) {
      for my $srv (@ready) {
        my $sock = $srv->accept or next;
        my ($method, $rpath) = split / /, (<$sock> // '');
        last SERVE if '/stop' eq ($rpath // '');
        my ($length, $sent) = (0, '');
        while (defined(my $line = <$sock>)) {
          my ($name, $value) = $line =~ /\A([^:]+):\s*(.*?)\r?\n\z/ or last;
          $length = $value if 'content-length' eq lc $name;
        }
        read($sock, $sent, $length) if $length;
        $sent =~ s/\r?\n/ /g;
        my $hop = $srv == $api && '/api/auth/token' eq $rpath;
        push @records, join("\t", $hop ? 'exchange' : $srv == $api ? 'origin' : 'other',
          $method, $rpath, $sent);
        my $body = $srv == $api ? '{"access_token":"MOVED01"}' : '{"access_token":"ELSEWHERE01"}';
        $body = '' if $hop;
        print {$sock} 'HTTP/1.1 ' . ($hop ? $status : 200) . " X\r\n"
          . ($hop ? "Location: $location\r\n" : '') . "Content-Type: application/json\r\n"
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

  my $base = "http://127.0.0.1:$apiport/api";
  my $sdk = ProjectNameSDK->new(keyed({
    'base' => $base,
    'refresh' => 'REFRESH01',
    'allow' => { 'op' => [qw(direct graphql list load create update patch remove)] },
    'feature' => { 'secrets' => {
      'active' => 1,
      'name' => 'refresh_token',
      # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
      'exchange' => { 'active' => 1, 'url' => "$base/auth/token", %{ $exchange // {} } },
    } },
  }));
  my $res = eval { $sdk->direct({ 'path' => '/thing' }) };
  my $message = defined $res ? (defined $res->{err} ? "$res->{err}" : 'ok') : "$@";

  my $stop = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $apiport);
  print {$stop} "GET /stop HTTP/1.0\r\n\r\n" if $stop;
  my ($exchanged, @arrived) = (0);
  while (defined(my $line = <$seen_r>)) {
    chomp $line;
    if (0 == index($line, "exchange\t")) { $exchanged++ }
    else { push @arrived, $line }
  }
  waitpid($pid, 0);
  return ($message, \@arrived, $base, $exchanged);
}

SKIP: {
  clear_env();
  my @answers = ([307, 'http://127.0.0.1:OTHER/api/auth/token'],
    [308, 'http://127.0.0.1:OTHER/api/auth/token'],
    [302, 'http://127.0.0.1:OTHER/api/auth/token'], [307, '/api/moved/token']);
  my ($refused, @followed, @allowed) = (0);
  for my $answer (@answers) {
    my ($message, $arrived, $base) = redirect_exchange(@$answer);
    skip('no fork', 3) unless $arrived;
    push @followed, map { "$answer->[0] to $answer->[1]: $_" } @$arrived;
    if (0 <= index($message, "token exchange failed: $answer->[0] from $base/auth/token")) {
      $refused++;
    }
    else {
      push @allowed, "$answer->[0] to $answer->[1]: $message";
    }
  }

  print STDERR 'secrets: exchange refused ' . $refused . ' redirect(s), '
    . scalar(@followed) . " followed\n";

  is_deeply(\@followed, [], 'exchange redirect: nothing followed a refused exchange');
  is_deeply(\@allowed, [], 'exchange redirect: each redirect is a failed exchange');
  is($refused, scalar @answers, 'exchange redirect: every case refused');
}

SKIP: {
  clear_env();
  require JSON::PP;
  my $moved = sub {
    my ($line, $path) = @_;
    my ($tag, $method, $rpath, $sent) = split /\t/, ($line // ''), 4;
    my $body = eval { JSON::PP::decode_json($sent // '') };
    return 'origin' eq $tag && 'POST' eq $method && $path eq ($rpath // '')
      && 'HASH' eq ref $body && 1 == keys %$body && 'REFRESH01' eq ($body->{refresh_token} // '');
  };
  # Each case: the status, the Location, and the path the exchange is asked
  # again at, or undef where the redirect is refused.
  my @cases = ([307, '/api/moved/token', '/api/moved/token'],
    [308, 'http://127.0.0.1:ORIGIN/api/moved/token', '/api/moved/token'],
    # A Location of a query alone keeps the path that answered.
    [307, '?step=2', '/api/auth/token?step=2'],
    [307, 'http://127.0.0.1:OTHER/api/auth/token', undef],
    [302, '/api/moved/token', undef], [307, '/api/auth/token', undef]);
  my ($followed, $refused, $looped, $elsewhere, @wrong) = (0, 0, 0, 0);
  for my $case (@cases) {
    my ($status, $location, $path) = @$case;
    my ($message, $arrived, $base, $exchanged) =
      redirect_exchange($status, $location, { 'redirect' => 'same-origin' });
    skip('no fork', 5) unless $arrived;
    my @origin = grep { 0 == index($_, "origin\t") } @$arrived;
    $elsewhere += grep { 0 == index($_, "other\t") } @$arrived;
    my $seen = "$status to $location: $message [" . join(' | ', @$arrived) . ']';
    if (defined $path) {
      if ('ok' eq $message && 2 == @origin && $moved->($origin[0], $path)) { $followed++ }
      else { push @wrong, $seen }
    }
    elsif (0 == @origin
      && 0 <= index($message, "token exchange failed: $status from $base/auth/token")) {
      $refused++;
    }
    else {
      push @wrong, $seen;
    }
    $looped = $exchanged if '/api/auth/token' eq $location;
  }

  print STDERR 'secrets: exchange opt-in followed ' . $followed
    . ' redirect(s) on its own origin, refused ' . $refused . ', ' . $elsewhere
    . " elsewhere\n";

  is($elsewhere, 0, 'exchange opt-in: nothing reached another origin');
  is_deeply(\@wrong, [], 'exchange opt-in: each case as the rule says');
  is($followed, 3, 'exchange opt-in: three redirects on its own origin followed');
  is($refused, 3, 'exchange opt-in: three redirects refused');
  # A redirect to itself is followed up to the hop limit and no more.
  is($looped, 6, 'exchange opt-in: the loop asked the exchange six times');
}

# --- The client-credentials grant ------------------------------------------
#
# A form body, the client's own Basic credentials, and the token renewed on
# a refusal or once its life is spent.

{
  clear_env();
  my $clientid = 'CLIENT01';
  # Each half is form-encoded before the pair is joined: the colon, the
  # slash and the space must not reach the Basic value as they are.
  my $clientsecret = 'S3CR:ET/01 x';
  my $pair = MIME::Base64::encode_base64('CLIENT01:S3CR%3AET%2F01+x', '');
  my $grant = 'grant_type=client_credentials';
  $ENV{$ENVPREFIX . 'CLIENT_ID'} = $clientid;
  $ENV{$ENVPREFIX . 'CLIENT_SECRET'} = $clientsecret;
  my %seen = ('refreshed' => 0, 'refusal' => 0, 'expiry' => 0, 'getonly' => 0, 'leaks' => 0);

  my $grant_sdk = sub {
    my ($stub, $x, $extra) = @_;
    return secrets_sdk($stub, {
      'providers' => [{ 'kind' => 'env', 'prefix' => $ENVPREFIX }],
      'exchange' => { 'active' => 1, 'grant' => 'client_credentials', %{ $x || {} } },
    }, { %{ $extra || {} }, 'base' => 'http://grant.test/api' });
  };

  # Every refresh was the grant: this form body, and the client's own Basic
  # credentials.
  my $granted = sub {
    my ($stub, $body, $basic, $what) = @_;
    for my $call (@{ token_calls($stub) }) {
      is($call->{ctype}, 'application/x-www-form-urlencoded', "grant: $what: form-encoded");
      is($call->{authorization}, 'Basic ' . (defined $basic ? $basic : $pair),
        "grant: $what: the client's Basic credentials");
      is($call->{body}, $body, "grant: $what: the form body");
      is($call->{redirect}, 'manual', "grant: $what: no redirect followed");
    }
    $seen{refreshed} += scalar @{ token_calls($stub) };
  };

  # A value as a form body carries it.
  my $form = sub {
    my ($s) = @_;
    utf8::encode($s) if utf8::is_utf8($s);
    $s =~ s/([^A-Za-z0-9*\-._ ])/sprintf('%%%02X', ord $1)/ge;
    $s =~ tr/ /+/;
    return $s;
  };

  my $stub = counting_fetch();
  $grant_sdk->($stub, {}, { 'client' => { 'scope' => 'payments:read accounts' } })
    ->direct({ 'path' => '/thing' });
  is(scalar @{ token_calls($stub) }, 1, 'grant: one refresh');
  $granted->($stub, $grant . '&scope=payments%3Aread+accounts', undef, 'with a scope');
  is(scalar @{ api_calls($stub) }, 1, 'grant: one API call');
  credential_is(api_calls($stub)->[0]{auth}, 'ACCESS01', 'grant: the request carries the token');

  $stub = counting_fetch('expires' => 3600);
  my $sdk = $grant_sdk->($stub);
  $sdk->direct({ 'path' => '/one' });
  $sdk->direct({ 'path' => '/two' });
  is(scalar @{ token_calls($stub) }, 1, 'grant: a token still in its life is not refreshed');
  $granted->($stub, $grant, undef, 'without a scope');
  credential_is(api_calls($stub)->[1]{auth}, 'ACCESS01', 'grant: the token serves the next request');

  # The pair can meet a set whose scheme declares its own exchange: the
  # refresh goes there.
  my $explicit = sub { { 'id' => 'EXPLICITID01', 'secret' => 'EXPLICITSECRET01' } };
  my $met = ProjectNameTestRunner::set_of(ProjectNameTestRunner::at_path(
    { 'client' => $explicit->(), 'base' => 'http://grant.test/api' }));
  my ($exchange) = map { $_->{exchange} } grep { 'HASH' eq ref $_ && defined $_->{exchange} }
    @{ 'HASH' eq ref $met && 'ARRAY' eq ref $met->{scheme} ? $met->{scheme} : [] };
  my $xurl = 'HASH' eq ref $exchange ? $exchange->{url} : undef;
  my $xpath = defined $xurl && "$xurl" =~ m{^[A-Za-z][A-Za-z0-9+.-]*://[^/?#]*/+([^?#]*)} ? $1 : '';
  $stub = counting_fetch('' eq $xpath ? () : ('path' => $xpath));
  $sdk = $grant_sdk->($stub, {}, { 'client' => $explicit->() });
  my $paid = $sdk->direct({ 'path' => '/thing' });
  is($paid->{ok}, 1, 'grant: explicit client credentials: the request succeeded')
    or diag(defined $paid->{err} ? "$paid->{err}" : '');
  is(scalar @{ token_calls($stub) }, 1, 'grant: explicit client credentials: one refresh');
  is(token_calls($stub)->[0]{url}, $xurl, 'grant: explicit client credentials: the declared exchange')
    if defined $xurl;
  my $scope = 'HASH' eq ref $exchange && defined $exchange->{scope}
    ? '&scope=' . $form->($exchange->{scope}) : '';
  $granted->($stub, $grant . $scope, MIME::Base64::encode_base64('EXPLICITID01:EXPLICITSECRET01', ''),
    'explicit client credentials');
  is($sdk->{_secrets}->sekreto->getfrom('options', 'client.id'), 'EXPLICITID01',
    'grant: an explicit client id is the options store\'s');

  $stub = counting_fetch('apistatus' => [401, 200]);
  my $res = $grant_sdk->($stub)->direct({ 'path' => '/thing' });
  is(scalar @{ token_calls($stub) }, 2, 'grant: a 401 refreshes the token');
  $granted->($stub, $grant, undef, 'on a refusal');
  is(scalar @{ api_calls($stub) }, 2, 'grant: the request is retried');
  credential_is(api_calls($stub)->[1]{auth}, 'ACCESS02', 'grant: the retry carries the new token');
  ok($res->{ok}, 'grant: the caller sees the successful retry');
  $seen{refusal}++;

  $stub = counting_fetch('expires' => 1);
  $sdk = $grant_sdk->($stub);
  $sdk->direct({ 'path' => '/one' });
  my $before = scalar @{ token_calls($stub) };
  Time::HiRes::sleep(1.1);
  $sdk->direct({ 'path' => '/two' });
  my $refreshed = scalar @{ token_calls($stub) };
  ok($refreshed > $before, 'grant: a token past its expires_in is renewed before it is sent');
  $granted->($stub, $grant, undef, 'on expiry');
  is(scalar @{ api_calls($stub) }, 2, 'grant: the renewal waited for no refusal');
  credential_is(api_calls($stub)->[1]{auth}, "ACCESS0$refreshed", 'grant: the renewed token is sent');
  $seen{expiry}++;

  delete $ENV{$ENVPREFIX . 'CLIENT_SECRET'};
  $stub = counting_fetch();
  $res = $grant_sdk->($stub)->direct({ 'path' => '/thing' });
  my $msg = ref $res->{err} ? $res->{err}->msg : "$res->{err}";
  ok(!$res->{ok} && 0 <= index($msg,
    "no client credentials: the provider chain has no 'client.secret'"),
    "grant: no client credentials is an error: $msg");
  is($stub->{sent}, 0, 'grant: nothing went out without the client credentials');
  $ENV{$ENVPREFIX . 'CLIENT_SECRET'} = $clientsecret;

  # No system.fetch: a supplied one is the caller's, and is not guarded.
  # Nothing listens on port 9, so a refresh the guard let through fails there.
  {
    local $ENV{'VOXGIG_GETONLY_GUARD'} = 'TRUE';
    my $guarded = ProjectNameSDK->new(keyed({
      'base' => 'http://127.0.0.1:9/api',
      'allow' => { 'op' => [qw(direct graphql list load create update patch remove)] },
      'feature' => { 'secrets' => {
        'active' => 1,
        'providers' => [{ 'kind' => 'env', 'prefix' => $ENVPREFIX }],
        'exchange' => { 'active' => 1, 'grant' => 'client_credentials' },
      } },
    }));
    $res = $guarded->direct({ 'path' => '/thing' });
  }
  my $refusal = $res->{err};
  ok(!$res->{ok} && Scalar::Util::blessed($refusal) && 'fetch_getonly_block' eq $refusal->code
    && 0 <= index($refusal->msg, 'blocked POST /api/auth/token'),
    'grant: a GET-only run refuses the refresh before anything is sent');
  $seen{getonly}++;

  # Refreshed, refused, and the second refresh fails: the refusal is the
  # answer. Then the first refresh fails.
  $stub = counting_fetch('apistatus' => [401], 'tokenok' => 1);
  $sdk = $grant_sdk->($stub);
  my $failed = $sdk->direct({ 'path' => '/thing' });
  is(scalar @{ token_calls($stub) }, 2, 'grant: refreshed, then the second refresh failed');
  ok(!$failed->{ok}, 'grant: the refusal is the answer');

  my $broken = $grant_sdk->(counting_fetch('tokenok' => 0))->direct({ 'path' => '/thing' });
  my $brokenmsg = ref $broken->{err} ? $broken->{err}->msg : "$broken->{err}";
  ok(!$broken->{ok} && 0 <= index($brokenmsg, 'token exchange failed: 500'),
    "grant: a failed first refresh is the error: $brokenmsg");

  my $plain = sub {
    my ($v) = @_;
    my $out = eval { Voxgig::Struct::jsonify($v) };
    return defined $out ? $out : '';
  };
  my $rootctx = $sdk->get_root_ctx;
  my @surfaces = (
    $plain->($sdk->options),
    $plain->($failed),
    $plain->($broken),
    $brokenmsg,
    '' . $sdk->get_utility->{clean}->($rootctx,
      "id $clientid, secret $clientsecret, basic $pair"),
  );
  my @leaked = grep {
    my $surface = $_;
    grep { 0 <= index($surface, $_) } ($clientid, $clientsecret, $pair)
  } @surfaces;
  $seen{leaks} += scalar @leaked;
  is_deeply(\@leaked, [], 'grant: no client credential is carried out');

  print STDERR 'secrets: client credentials grant refreshed ' . $seen{refreshed}
    . ' token(s), renewed ' . $seen{refusal} . ' on a refusal and ' . $seen{expiry}
    . ' on expiry, refused ' . $seen{getonly} . ' under GET-only, ' . $seen{leaks}
    . " leak(s)\n";

  delete $ENV{$ENVPREFIX . 'CLIENT_ID'};
  delete $ENV{$ENVPREFIX . 'CLIENT_SECRET'};
}

# With the feature active the auth step leaves no mark, since the credential
# is placed later, at the transport: a refusal reads as the server sent it.
SKIP: {
  my %seen = ('resolved' => 0, 'refreshed' => 0, 'none' => 0);

  skip(ProjectNameTestRunner::UNCALLED(), 1) unless ProjectNameTestRunner::askable();

  my $refused = sub {
    my ($stub, $sopts, $what) = @_;
    my ($out, $msg) = drive_until(secrets_sdk($stub, $sopts), 'reached the transport',
      sub { scalar @{ api_calls($stub) } });
    ok(!$out, "bare: $what: a 401 fails the operation");
    like($msg, qr/request: 401: [^:]*\z/, "bare: $what: the refusal reads bare");
  };

  clear_env();
  $ENV{$CREDENV} = 'BAREKEY01';
  my $stub = counting_fetch('apistatus' => [401]);
  $refused->($stub, envchain(), 'resolved');
  credential_is(api_calls($stub)->[0]{auth}, 'BAREKEY01', 'bare: the chain resolved');
  $seen{resolved}++;

  clear_env();
  $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'BAREREFRESH01';
  $stub = counting_fetch('apistatus' => [401, 401]);
  $refused->($stub, envchain('name' => 'refresh_token', 'exchange' => { 'active' => 1 }), 'refreshed');
  is(scalar @{ api_calls($stub) }, 2, 'bare: the refusal was retried with a refreshed token');
  credential_is(api_calls($stub)->[1]{auth}, 'ACCESS02', 'bare: the retry');
  $seen{refreshed}++;

  clear_env();
  $stub = counting_fetch('apistatus' => [401]);
  $refused->($stub, envchain(), 'none');
  no_credential(api_calls($stub)->[0]{auth}, 'bare: nothing resolved');
  $seen{none}++;

  print STDERR "secrets: 401 bare with a resolved credential: $seen{resolved}, after a refresh: "
    . "$seen{refreshed}, with none: $seen{none}\n";
}

# --- What the caller sets under the credential's name --------------------------

# A header name in lower case, and with its first letter upper case.
sub spellings { return (lc $_[0], ucfirst lc $_[0]) }

# The values a request carries under a header name, however it is spelled.
sub values_of {
  my ($call, $name) = @_;
  my $headers = 'HASH' eq ref $call->{headers} ? $call->{headers} : {};
  return [map { "$headers->{$_}" } grep { lc $name eq lc $_ } sort keys %$headers];
}

# Where a scheme sends its credential, and under what name.
sub place_of {
  my ($scheme) = @_;
  my $auth = 'HASH' eq ref $scheme->{auth} ? $scheme->{auth} : {};
  return ($auth->{in} // 'header', $auth->{name} // 'Authorization');
}

# The options that set a value under a scheme's name for every call: a header
# or a cookie, in each spelling of the header, or a parameter's default.
sub ways {
  my ($scheme, $value) = @_;
  my ($where, $name) = place_of($scheme);
  return ({ 'params' => { $name => $value } }) if 'query' eq $where;
  ($name, $value) = ('cookie', "theme=dark; $name=$value") if 'cookie' eq $where;
  return map { +{ 'headers' => { $_ => $value } } } spellings($name);
}

sub shown { return Voxgig::Struct::jsonify([@_], { 'indent' => 0 }) }

# Whether a value that went out as a credential is one the cleaned copies mask.
sub registered {
  my ($sdk, $value) = @_;
  return shown($sdk->get_utility->{clean}->($sdk->get_root_ctx, { 'probe' => $value })) !~ /\Q$value\E/;
}

# An operation that declares the scheme's name as an argument, which its match
# gives or not, through the steps it takes to its response.
sub operate {
  my ($sdk, $scheme, $match) = @_;
  my ($where, $name) = place_of($scheme);
  my $utility = $sdk->get_utility;
  my $ctx = $utility->{make_context}->({
    'opname' => 'load',
    'point' => { 'parts' => ['thing'], 'params' => [], 'alias' => {}, 'transform' => {},
      'args' => { 'params' => [], $where => [{ 'name' => $name, 'orig' => $name, 'kind' => $where }] } },
    'reqmatch' => $match // {},
  }, $sdk->get_root_ctx);
  for my $step (qw(make_spec make_request)) {
    my (undef, $err) = $utility->{$step}->($ctx);
    die $err if defined $err;
  }
  return;
}

{
  # The scheme these clients send.
  my $owned = { 'auth' => { 'in' => $CREDIN, 'name' => $CREDNAME } };
  my @ways = ways($owned, 'OWN01');

  # A refused client: the key as its option with the feature off, or the feature
  # on with a chain that resolves nothing, the key, or a refresh token that gets
  # one.
  my $with_chain = sub {
    my ($state, $extra) = @_;
    clear_env();
    $ENV{$CREDENV} = 'HELDKEY01' if 'key' eq $state;
    $ENV{$ENVPREFIX . 'REFRESH_TOKEN'} = 'REFRESH01' if 'token' eq $state;
    my $stub = counting_fetch('apistatus' => [401]);
    my $sopts = envchain('token' eq $state
      ? ('name' => 'refresh_token', 'exchange' => { 'active' => 1 }) : ());
    if ('option' eq $state) {
      $sopts->{active} = 0;
      $extra = { %{ $extra || {} }, %{ cred('HELDKEY01', 'PASS01') } };
    }
    return ($stub, secrets_sdk($stub, $sopts, $extra));
  };

  my ($own, $kept) = (0, 0);
  for my $state (qw(option empty key token)) {
    for my $way (@ways) {
      my ($stub, $sdk) = $with_chain->($state);
      my @calls = 'query' ne $CREDIN ? ({ 'ctrl' => $way }, $way)
        : ({ 'query' => { $CREDNAME => 'OWN01' } }, { 'path' => "/thing?$CREDNAME=OWN01" });
      $sdk->direct({ 'path' => '/thing', %$_ }) for @calls;
      # A query argument is not the call's own.
      operate($sdk, $owned, { $CREDNAME => 'OWN01' }) if 'query' ne $CREDIN;
      my $which = "own: $state, " . shown($way);
      is(scalar @{ token_calls($stub) }, 0, "$which: no token refreshed");
      is(scalar @{ api_calls($stub) }, 'query' eq $CREDIN ? 2 : 3, "$which: no refusal retried");
      for my $call (@{ api_calls($stub) }) {
        $own++;
        $kept++ if is(carried($call, $owned), 'OWN01', "$which: sent as passed");
      }
    }
  }
  print STDERR "secrets: the call's own $CREDIN kept on $kept of $own request(s)\n";

  my %count = ('sent' => 0, 'replaced' => 0);
  my @given = map { [$_, {}] } @ways;
  # A query argument does as the client's own parameter.
  push @given, [{}, { $CREDNAME => 'OWN01' }] if 'query' eq $CREDIN;
  for my $off (0, 1) {
    for my $state (qw(option empty key token)) {
      for my $case (@given) {
        my ($way, $match) = @$case;
        my ($stub, $sdk) = $with_chain->($state, { %$way, ($off ? ('auth' => { 'active' => 0 }) : ()) });
        operate($sdk, $owned, $match);
        my $held = !$off && 'empty' ne $state;
        my $refused = $held && 'token' eq $state;
        my $which = ($off ? 'auth off, ' : '') . "$state, " . shown($way, $match);
        is(scalar @{ token_calls($stub) }, $refused ? 2 : 0, "client's: $which: the tokens refreshed");
        my @calls = @{ api_calls($stub) };
        is(scalar @calls, $refused ? 2 : 1, "client's: $which: the requests sent");
        for my $i (0 .. $#calls) {
          my $value = !$held ? 'OWN01' : credential(
            $refused ? 'ACCESS0' . (1 + $i) : 'HELDKEY01', 'option' eq $state ? 'PASS01' : '');
          $count{ $held ? 'replaced' : 'sent' }++
            if is(carried($calls[$i], $owned), $value, "client's: $which: one value goes out");
        }
        is(registered($sdk, 'OWN01') ? 1 : 0, $held ? 0 : 1, "client's: $which: a value to clean where it goes out")
          if %$match;
      }
    }
  }
  print STDERR "secrets: the client's $CREDIN sent on $count{sent} request(s), replaced on $count{replaced}\n";

  # An uncached chain that no longer has the value: what the client sets goes
  # out again. A project may start cache for every client, which would answer
  # the repeat.
  for my $way (@ways) {
    clear_env();
    my $value = 'REVOCABLE01';
    my $stub = counting_fetch();
    my $sdk = live_sdk($stub, { %$way, 'feature' => { 'cache' => { 'active' => 0 },
      'secrets' => { 'active' => 1, 'cache' => 0, 'providers' => [{
        'lookup' => sub { $CREDID eq $_[0] ? $value : undef }, 'describe' => sub { 'revocable:test' },
      }] } } });
    operate($sdk, $owned);
    $value = undef;
    operate($sdk, $owned) for 1 .. 2;
    is_deeply([map { carried($_, $owned) } @{ api_calls($stub) }], [credential('REVOCABLE01'), 'OWN01', 'OWN01'],
      "client's: " . shown($way) . ' where an uncached chain stops answering');
    ok(registered($sdk, 'OWN01'), "client's: " . shown($way) . ' is then a value to clean');
  }
  clear_env();
}


# --- Sets of schemes ---------------------------------------------------------

# The sets of schemes this SDK chooses between.
my @SETS = grep { 'HASH' eq ref $_ && 'ARRAY' eq ref $_->{scheme} }
  @{ ProjectNameConfig::make_config()->{sets} // [] };

# What a request carries under one scheme of a set, where that scheme places it.
sub carried {
  my ($call, $scheme) = @_;
  my ($where, $name) = place_of($scheme);
  my @found = 'header' eq $where ? @{ values_of($call, $name) } : ();
  if ('query' eq $where) {
    my (undef, $query) = split /\?/, ($call->{url} // ''), 2;
    for my $pair (split /&/, $query // '') {
      my ($key, $val) = split /=/, $pair, 2;
      push @found, unescape($val // '') if $name eq unescape($key // '');
    }
  }
  elsif ('cookie' eq $where) {
    for my $piece (split /;/, join(', ', @{ values_of($call, 'cookie') })) {
      (my $cookie = $piece) =~ s/^\s+|\s+$//g;
      my ($key, $val) = split /=/, $cookie, 2;
      push @found, $val // '' if $name eq ($key // '');
    }
  }
  return @found ? join(', ', @found) : undef;
}

sub formed {
  my ($scheme, $value) = @_;
  my $auth = 'HASH' eq ref $scheme->{auth} ? $scheme->{auth} : {};
  my $prefix = 'header' eq ($auth->{in} // 'header') && defined $auth->{prefix} && !ref $auth->{prefix}
    ? $auth->{prefix} : '';
  return '' eq $prefix ? $value : "$prefix $value";
}

sub env_of {
  my ($id) = @_;
  return $ENVPREFIX . uc join('_', split /\./, $id);
}

sub holding {
  my $opts = {};
  my $option = ProjectNameTestRunner::option_table();
  ProjectNameTestRunner::place($opts, $option->{ $_->[0] }{path}, $_->[1]) for @_;
  return $opts;
}

# A live client of a set, never pinned to another scheme, with the secrets
# feature's options as given.
sub set_sdk {
  my ($stub, $set, $sopts, $extra) = @_;
  my %o = %{ $extra || {} };
  $o{base} = $RAWBASE unless exists $o{base};
  $o{allow} = { 'op' => [qw(direct graphql list load create update patch remove)] };
  $o{system} = { 'fetch' => $stub->{fetch} };
  $o{auth} = { 'scheme' => $set->{name} };
  $o{feature} = { 'secrets' => { 'active' => 1, %$sopts } };
  return ProjectNameTestRunner::extended_client(\%o);
}

# A field of a form-encoded body.
sub form_field {
  my ($body, $name) = @_;
  for my $pair (split /&/, $body // '') {
    my ($key, $val) = map { (my $part = $_) =~ tr/+/ /; unescape($part) } split /=/, $pair, 2;
    return $val if $name eq $key;
  }
  return undef;
}

# The path of an exchange's url, which the stub answers as the token endpoint.
sub token_path {
  my ($exchange) = @_;
  return 'auth/token' unless defined $exchange->{url} && !ref $exchange->{url};
  my ($path) = $exchange->{url} =~ m{\A[A-Za-z][A-Za-z0-9+.-]*://[^/?#]*/*([^?#]*)};
  return $path // '';
}

{
  my %seen = ('records' => 0, 'several' => 0, 'basic' => 0, 'signing' => 0, 'first' => 0,
    'refresh' => 0, 'credname' => 0, 'given' => 0, 'scope' => 0, 'again' => 0,
    'beside' => 0, 'gave' => 0, 'alone' => 0);
  my $features = ProjectNameConfig::make_config()->{feature} // {};
  my $lone = sub {
    my ($kind, $test) = @_;
    my ($set) = grep {
      1 == @{ $_->{scheme} } && $kind eq ($_->{scheme}[0]{kind} // '') && (!$test || $test->($_->{scheme}[0]))
    } @SETS;
    return $set;
  };
  my %rawkind = map { ($_ => 1) } @{ ProjectNameTestRunner::RAW() };
  my %refreshing = map { ($_ => 1) } qw(client refresh);
  # A set of several schemes that each send a key as given.
  my $raw = sub {
    my ($set) = @_;
    return 1 < @{ $set->{scheme} } && !grep { !$rawkind{ $_->{kind} // '' } } @{ $set->{scheme} };
  };
  my $distinct = sub {
    my @ids = ProjectNameTestRunner::set_ids($_[0]);
    my %env = map { (env_of($_) => 1) } @ids;
    return scalar(keys %env) == scalar(@ids);
  };

  SKIP: {
    clear_env();
    # Records that meet as environment names are one variable there.
    my ($set) = grep { $raw->($_) && $distinct->($_) } @SETS;
    skip('no set of this SDK sends several schemes that each place a key', 1) unless $set;
    my @ids = ProjectNameTestRunner::set_ids($set);
    $ENV{ env_of($ids[$_]) } = 'CHAINED0' . $_ for 0 .. $#ids;
    my $stub = counting_fetch();
    my $res = set_sdk($stub, $set, envchain())->direct({ 'path' => '/thing' });
    is($res->{ok}, 1, 'sets: a set of several schemes is answered');
    my $call = api_calls($stub)->[0];
    for my $scheme (@{ $set->{scheme} }) {
      my ($id) = ProjectNameTestRunner::slot_ids($scheme);
      my ($at) = grep { $ids[$_] eq $id } 0 .. $#ids;
      is(carried($call, $scheme), formed($scheme, "CHAINED0$at"),
        "sets: each record of a set of several schemes is asked of the chain by its own id: $scheme->{name}");
    }
    $seen{records} += @ids;
    $seen{several}++;
    delete $ENV{ env_of($_) } for @ids;
  }

  SKIP: {
    my ($set) = grep { 1 < @{ $_->{scheme} } } @SETS;
    skip('every set of this SDK holds one scheme', 1) unless $set;
    my $built = eval {
      ProjectNameSDK->test(undef, ProjectNameTestRunner::at_path({
        'auth' => { 'scheme' => $set->{name} },
        'feature' => { 'secrets' => { 'active' => 1, %{ envchain('name' => 'zzname') } } },
      }));
      1;
    };
    my $err = $@;
    ok(!$built, 'sets: feature.secrets.name is refused where the chosen set asks for several records');
    is(ref $err ? $err->{code} : '', 'secrets_name', 'sets: the refusal is secrets_name') or diag("$err");
    like("$err", qr/'\Q$set->{name}\E'/, 'sets: the refusal names the set');
  }

  SKIP: {
    clear_env();
    my $set = $lone->('basic');
    skip('no set of this SDK sends HTTP Basic alone', 1) unless $set;
    my $scheme = $set->{scheme}[0];
    my ($user, $pass) = ProjectNameTestRunner::slot_ids($scheme);
    $ENV{ env_of($user) } = 'CHAINUSER01';
    $ENV{ env_of($pass) } = 'CHAINPASS01';
    my $stub = counting_fetch();
    my $res = set_sdk($stub, $set, envchain())->direct({ 'path' => '/thing' });
    is($res->{ok}, 1, 'sets: a Basic set is answered');
    is(carried(api_calls($stub)->[0], $scheme),
      formed($scheme, MIME::Base64::encode_base64('CHAINUSER01:CHAINPASS01', '')),
      'sets: a Basic set asks the chain for its user and its password by their ids');
    $seen{records} += 2;
    $seen{basic}++;
    delete $ENV{ env_of($_) } for $user, $pass;
  }

  SKIP: {
    clear_env();
    my $set = $lone->('hmac');
    skip('no set of this SDK signs alone with the hmac feature generated', 1)
      unless $set && exists $features->{hmac};
    my $scheme = $set->{scheme}[0];
    my ($id, $secret) = ProjectNameTestRunner::slot_ids($scheme);
    my $header = lc($scheme->{hmac}{header} // 'authorization');
    my @signed;
    my $signed_by = sub {
      my ($opts) = @_;
      my @sent;
      my $fetch = sub {
        my ($url, $fetchdef) = @_;
        push @sent, { %{ $fetchdef->{headers} || {} } };
        return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => { 'content-type' => 'application/json' },
          'json' => sub { {} }, 'body' => '{}' }, undef);
      };
      my %feature = (%{ $opts->{feature} || {} }, 'hmac' => { 'active' => 1 });
      $feature{test} = { 'active' => 0 } if exists $features->{test};
      my $sdk = ProjectNameSDK->new(ProjectNameTestRunner::at_path({
        %$opts,
        'test' => { 'active' => 1 },
        'base' => 'http://sign.test', 'path' => { 'prefix' => '', 'suffix' => '' },
        'auth' => { 'scheme' => $set->{name} },
        'system' => { 'fetch' => $fetch, 'now' => 1664932648, 'nonce' => 'n0' },
        'feature' => \%feature,
      }));
      $sdk->direct({ 'method' => 'GET', 'path' => '/thing' });
      push @signed, @sent;
      return $sent[0] ? $sent[0]{$header} : undef;
    };

    my $given = $signed_by->(holding([$id, 'SIGNID01'], [$secret, 'SIGNSECRET01']));
    $ENV{ env_of($id) } = 'SIGNID01';
    $ENV{ env_of($secret) } = 'SIGNSECRET01';
    my $chained = $signed_by->({ 'feature' => { 'secrets' => { 'active' => 1, %{ envchain() } } } });
    # With the exchange on, the set has no scheme to place a refreshed token:
    # it refreshes none, and its request goes out signed as before.
    my $exchanged = $signed_by->({
      %{ holding([$id, 'SIGNID01'], [$secret, 'SIGNSECRET01']) },
      'refresh' => 'REFRESH01',
      'feature' => { 'secrets' => { 'active' => 1, 'exchange' => { 'active' => 1 } } },
    });
    ok(defined $given && '' ne $given, 'sets: the signer signed with its key given');
    is($chained, $given, "sets: the signer asks the chain for its key by each record's id");
    is($exchanged, $given, 'sets: with the exchange on, the signing set signs as without it');
    is(scalar @signed, 3, 'sets: one signed request of each client');
    my $beside = 0;
    for my $headers (@signed) {
      my @others = grep {
        $header ne lc $_ && ('authorization' eq lc $_ || "$headers->{$_}" =~ /SIGNID01|SIGNSECRET01|ACCESS/)
      } sort keys %$headers;
      is_deeply(\@others, [], 'sets: no header beside the signature carries a credential');
      $beside += @others;
    }
    print STDERR 'secrets: signed ' . scalar(@signed) . " request(s) in $header, $beside credential header(s) beside it\n";
    $seen{records} += 2;
    $seen{signing}++;
    delete $ENV{ env_of($_) } for $id, $secret;
  }

  # As the auth step has it for the options' own credentials: what the caller
  # sets stands in for the scheme it names, and under the first set's name
  # gives way to another set the chain resolves.
  SKIP: {
    clear_env();
    # Where a scheme sends, and under what name, whatever a header's case.
    my $named = sub {
      my ($where, $name) = place_of($_[0]);
      return "$where:" . ('header' eq $where ? lc $name : $name);
    };
    my @raw = grep {
      $distinct->($_) && !grep { !$rawkind{ $_->{kind} // '' } } @{ $_->{scheme} }
    } @SETS;
    my @several = grep { 1 < @{ $_->{scheme} } } @raw;
    my @first = grep { 'hmac' ne ($_->{kind} // '') } @SETS ? @{ $SETS[0]{scheme} } : ();
    my %first = map { ($named->($_) => 1) } @first;
    my @others = !@first ? () : grep {
      $_ != $SETS[0] && !grep { $first{ $named->($_) } } @{ $_->{scheme} }
    } @raw;
    skip('no set of this SDK leaves a name for the caller to set', 1) unless @several || @others;

    my $send = sub {
      my ($set, $scheme, $way, @ids) = @_;
      $ENV{ env_of($_) } = 'CHAINED01' for @ids;
      my $stub = counting_fetch();
      operate(set_sdk($stub, $set, envchain(), $way), $scheme);
      delete $ENV{ env_of($_) } for @ids;
      is(scalar @{ api_calls($stub) }, 1, "caller's: $set->{name}: one request");
      return api_calls($stub)->[0] // {};
    };

    for my $set (@several) {
      for my $scheme (@{ $set->{scheme} }) {
        my @rest = grep { $_ != $scheme } @{ $set->{scheme} };
        for my $way (ways($scheme, 'CALLER01')) {
          my $call = $send->($set, $scheme, $way, map { ProjectNameTestRunner::slot_ids($_) } @rest);
          my $which = "caller's: $set->{name}: " . shown($way);
          my $passed = is(carried($call, $scheme), 'CALLER01', "$which goes out");
          for my $other (@rest) {
            $passed = is(carried($call, $other), formed($other, 'CHAINED01'), "$which beside $other->{name}") && $passed;
          }
          $seen{beside}++ if $passed;
        }
      }
    }
    for my $set (@others) {
      for my $scheme (@first) {
        for my $way (ways($scheme, 'CALLER01')) {
          my $which = "caller's: $set->{name}: " . shown($way);
          $seen{gave}++ if is(carried($send->($set, $scheme, $way, ProjectNameTestRunner::set_ids($set)), $scheme),
            undef, "$which gives way");
          $seen{alone}++ if is(carried($send->($set, $scheme, $way), $scheme), 'CALLER01',
            "$which goes out where the set resolves nothing");
        }
      }
    }
  }

  SKIP: {
    clear_env();
    my $set = $lone->('client', sub { 'HASH' eq ref $_[0]{exchange} });
    skip('no set of this SDK sends a client credentials scheme with a declared exchange', 1) unless $set;
    my $scheme = $set->{scheme}[0];
    my $exchange = $scheme->{exchange};
    my $slot = $scheme->{slot};
    my $stub = counting_fetch('apistatus' => [401, 200], 'path' => token_path($exchange));
    my $sdk = set_sdk($stub, $set, { 'providers' => [], 'exchange' => { 'active' => 1 } }, {
      'base' => 'http://grant.test/api',
      %{ holding([$slot->{token}, 'CALLER01'], [$slot->{id}, 'CLIENT01'], [$slot->{secret}, 'SECRET01']) },
    });
    my $res = $sdk->direct({ 'path' => '/thing' });
    is($res->{ok}, 1, 'sets: a client set is answered') or diag(defined $res->{err} ? "$res->{err}" : '');
    my $api = api_calls($stub);
    is(scalar @$api, 2, 'sets: the refused request and its retry');
    is(carried($api->[0], $scheme), formed($scheme, 'CALLER01'), "sets: a client scheme spends the caller's token first");
    is(carried($api->[1], $scheme), formed($scheme, 'ACCESS01'), 'sets: the retry carries the token refreshed');
    my $refreshed = token_calls($stub);
    is(scalar @$refreshed, 1, 'sets: one refresh, on the refusal');
    is($refreshed->[0]{url}, $exchange->{url}, 'sets: refreshed at the declared exchange') if defined $exchange->{url};
    like($refreshed->[0]{body} // '', qr/\Agrant_type=client_credentials/, 'sets: refreshed with the client grant');
    is($refreshed->[0]{authorization}, 'Basic ' . MIME::Base64::encode_base64('CLIENT01:SECRET01', ''),
      "sets: refreshed with the client's own records");
    $seen{first}++;
  }

  SKIP: {
    clear_env();
    my $set = $lone->('refresh', sub {
      'HASH' eq ref $_[0]{exchange} && defined $_[0]{slot}{refresh} && !ref $_[0]{slot}{refresh}
    });
    skip('no set of this SDK sends a refresh scheme with a declared exchange', 1) unless $set;
    my $scheme = $set->{scheme}[0];
    my $exchange = $scheme->{exchange};
    my $slot = $scheme->{slot};
    my $field = defined $exchange->{request} && !ref $exchange->{request} ? $exchange->{request} : 'refresh_token';
    my $tokenname = env_of($slot->{token});
    my $refreshed_with = sub {
      my ($stub) = @_;
      my $res = set_sdk($stub, $set, envchain('exchange' => { 'active' => 1 }), {
        'base' => 'http://grant.test/api', %{ holding([$slot->{token}, 'CALLER01']) },
      })->direct({ 'path' => '/thing' });
      is($res->{ok}, 1, 'sets: a refresh set is answered') or diag(defined $res->{err} ? "$res->{err}" : '');
      my $refreshed = token_calls($stub);
      is(scalar @$refreshed, 1, 'sets: one refresh, on the refusal');
      my $body = @$refreshed ? Voxgig::Struct::parse_json($refreshed->[0]{body} // '{}') : {};
      return 'HASH' eq ref $body ? $body->{$field} : undef;
    };

    $ENV{ env_of($slot->{refresh}) } = 'CHAINREFRESH01';
    $ENV{$tokenname} = 'WRONGREFRESH01';
    my $stub = counting_fetch('apistatus' => [401, 200], 'path' => token_path($exchange));
    is($refreshed_with->($stub), 'CHAINREFRESH01',
      "sets: a refresh scheme asks the chain for its refresh token by that record's id");
    my $api = api_calls($stub);
    is(scalar @$api, 2, 'sets: the refused request and its retry');
    is(carried($api->[0], $scheme), formed($scheme, 'CALLER01'), "sets: the caller's token is spent first");
    is(carried($api->[1], $scheme), formed($scheme, 'ACCESS01'), 'sets: the retry carries the token refreshed');
    $seen{refresh}++;

    # Where the chain holds it under the credential's name alone, as 5.1.0
    # asked for it, the exchange still finds it.
    delete $ENV{ env_of($slot->{refresh}) };
    $ENV{$tokenname} = 'OLDREFRESH01';
    is($refreshed_with->(counting_fetch('apistatus' => [401, 200], 'path' => token_path($exchange))),
      'OLDREFRESH01', "sets: the refresh token is asked for by the credential's name where its own id holds none");
    $seen{credname}++;
    delete $ENV{$tokenname};
  }

  SKIP: {
    clear_env();
    my ($set) = grep { $raw->($_) && !$distinct->($_) } @SETS;
    skip('no set of this SDK sends two keys whose records meet as environment names', 1) unless $set;
    my @ids = ProjectNameTestRunner::set_ids($set);
    my $stub = counting_fetch();
    my $res = set_sdk($stub, $set, { 'providers' => [] },
      holding(map { [$ids[$_], "GIVEN0$_"] } 0 .. $#ids))->direct({ 'path' => '/thing' });
    my $pass = is($res->{ok}, 1, 'sets: a set given in code is answered')
      or diag(defined $res->{err} ? "$res->{err}" : '');
    my $call = api_calls($stub)->[0];
    for my $scheme (@{ $set->{scheme} }) {
      my ($id) = ProjectNameTestRunner::slot_ids($scheme);
      my ($at) = grep { $ids[$_] eq $id } 0 .. $#ids;
      $pass = is(carried($call, $scheme), formed($scheme, "GIVEN0$at"), 'sets: each value given in code'
        . " reaches its own scheme where two records meet as environment names: $scheme->{name}") && $pass;
    }
    $seen{given} += @ids if $pass;
  }

  SKIP: {
    clear_env();
    my @sets = grep {
      my $exchange = $_->{scheme}[0]{exchange};
      1 == @{ $_->{scheme} } && 'client' eq ($_->{scheme}[0]{kind} // '') && 'HASH' eq ref $exchange
        && defined $exchange->{scope} && !ref $exchange->{scope} && '' ne $exchange->{scope}
    } @SETS;
    skip('no set of this SDK sends a client scheme whose exchange declares a scope', 1) unless @sets;
    for my $set (@sets) {
      my $scheme = $set->{scheme}[0];
      my $slot = $scheme->{slot};
      my $stub = counting_fetch('path' => token_path($scheme->{exchange}));
      my $res = set_sdk($stub, $set, { 'providers' => [], 'exchange' => { 'active' => 1 } }, {
        'base' => 'http://grant.test/api',
        %{ holding([$slot->{id}, 'CLIENT01'], [$slot->{secret}, 'SECRET01']) },
      })->direct({ 'path' => '/thing' });
      my $pass = is($res->{ok}, 1, "sets: $set->{name}: a client set is answered")
        or diag(defined $res->{err} ? "$res->{err}" : '');
      my $refreshed = token_calls($stub);
      $pass = is(scalar @$refreshed, 1, "sets: $set->{name}: one refresh") && $pass;
      $pass = is(form_field($refreshed->[0]{body}, 'scope'), $scheme->{exchange}{scope},
        "sets: each client scheme asks for its token with the scope its own exchange declares: $set->{name}")
        && $pass;
      $seen{scope}++ if $pass;
    }
  }

  SKIP: {
    clear_env();
    my @sets = grep {
      my @schemes = @{ $_->{scheme} };
      2 == @schemes && (grep { $refreshing{ $_->{kind} // '' } && 'HASH' eq ref $_->{exchange} } @schemes)
        && (grep { $rawkind{ $_->{kind} // '' } } @schemes)
    } @SETS;
    skip('no set of this SDK sends a key beside a scheme that refreshes its token', 1) unless @sets;
    for my $set (@sets) {
      my ($refresher) = grep { $refreshing{ $_->{kind} // '' } } @{ $set->{scheme} };
      my ($key) = grep { $rawkind{ $_->{kind} // '' } } @{ $set->{scheme} };
      my $keyenv = env_of((ProjectNameTestRunner::slot_ids($key))[0]);
      my $slot = $refresher->{slot};
      my @given = 'client' eq $refresher->{kind} ? ([$slot->{id}, 'CLIENT01'], [$slot->{secret}, 'SECRET01'])
        : ([$slot->{refresh}, 'REFRESH01']);
      my $stub = counting_fetch('path' => token_path($refresher->{exchange}));
      delete $ENV{$keyenv};
      my $sdk = set_sdk($stub, $set, envchain('exchange' => { 'active' => 1 }), {
        'base' => 'http://grant.test/api', %{ holding(@given) },
      });
      my $first = $sdk->direct({ 'path' => '/one' });
      $ENV{$keyenv} = 'LATEKEY01';
      my $second = $sdk->direct({ 'path' => '/two' });
      delete $ENV{$keyenv};
      my $pass = is($first->{ok}, 1, "sets: $set->{name}: the first request is answered")
        or diag(defined $first->{err} ? "$first->{err}" : '');
      $pass = (is($second->{ok}, 1, "sets: $set->{name}: the second request is answered")
        or diag(defined $second->{err} ? "$second->{err}" : '')) && $pass;
      my $api = api_calls($stub);
      $pass = is(scalar @$api, 2, "sets: $set->{name}: two requests") && $pass;
      $pass = is(carried($api->[0], $key), undef, "sets: $set->{name}: the first request carries no key") && $pass;
      $pass = is(carried($api->[1], $key), formed($key, 'LATEKEY01'),
        "sets: a set the chain resolves in part is asked again on the next request: $set->{name}") && $pass;
      $pass = is(carried($api->[1], $refresher), formed($refresher, 'ACCESS01'), "sets: $set->{name}: the token refreshed")
        && $pass;
      $seen{again}++ if $pass;
    }
  }

  print STDERR "secrets: sets asked the chain for $seen{records} record(s) of $seen{several} set(s) of several"
    . " schemes, $seen{basic} Basic set(s) and $seen{signing} signing set(s), and spent the caller's token"
    . " first in $seen{first} client set(s)\n";
  print STDERR "secrets: refresh sets asked the chain for the refresh token by its own id in $seen{refresh}"
    . " set(s), and by the credential's name where that held none in $seen{credname}\n";
  print STDERR "secrets: $seen{given} value(s) given in code reached their own scheme, $seen{scope} token"
    . " request(s) carried their scheme's scope, and $seen{again} set(s) resolved in part were asked again\n";
  print STDERR "secrets: the caller's credential went out beside $seen{beside} set(s) resolved in part, gave way to"
    . " $seen{gave} other set(s), and went out for $seen{alone} that resolved none\n";
}

clear_env();

auth_off('option', 'auth' => { 'active' => 0 });

done_testing;
