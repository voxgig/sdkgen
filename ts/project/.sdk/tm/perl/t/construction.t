#!perl
# ProjectName SDK construction
#
# make_options over a config that declares a credential, its servers and its
# features: a client without the credential is refused unless exempt, a server
# is chosen by name, and only a generated feature can be switched on.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Cwd ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

my $CONFIG = {
  'main' => { 'name' => 'Probe' },
  'feature' => { 'secrets' => {}, 'test' => {} },
  'options' => ProjectNameTestRunner::at_path({
    'base' => 'https://{region}.api.example.test',
    'server' => { 'region' => 'eu' },
  }),
  'servers' => [
    { 'name' => 'production', 'url' => 'https://{region}.api.example.test',
      'variables' => { 'region' => 'eu' } },
    { 'name' => 'sandbox', 'url' => 'https://sandbox.example.test' },
  ],
  'credential' => [ProjectNameTestRunner::path_of('apikey'), ProjectNameTestRunner::path_of('secret')],
};

# The config's options where the generator sets them.
my $CONFIGURED = do {
  my $options = ProjectNameConfig::make_config()->{options};
  ProjectNameTestRunner::at_home(Voxgig::Struct::ismap($options) ? $options : {});
};

my $AUTHOFF = ProjectNameTestRunner::path_of('auth') . ' => undef';

sub construct {
  my ($options) = @_;
  my $client = ProjectNameSDK->test(undef, undef);
  my $utility = $client->get_utility;
  my $ctx = $utility->{make_context}->(
    { 'options' => ProjectNameTestRunner::at_path($options), 'config' => $CONFIG }, undef);
  $ctx->{client} = $client;
  $ctx->{utility} = $utility;
  return ProjectNameTestRunner::at_home($utility->{make_options}->($ctx));
}

sub refused {
  my ($options, $code, $label, @words) = @_;
  my $opts = eval { construct($options) };
  my $err = $@;
  ok(!defined $opts, "$label: construction fails");
  is(ref $err ? $err->{code} : '', $code, "$label: the error carries $code");
  like("$err", qr/\Q$_\E/, "$label: the error names $_") for @words;
}

my ($KEYPATH, $SECRETPATH) = @{ $CONFIG->{credential} };
refused({}, 'auth_required', 'no credential', "$KEYPATH and $SECRETPATH options", $AUTHOFF);
refused({ 'apikey' => 'k1' }, 'auth_required', 'a key alone', "the $SECRETPATH option");
refused({ 'apikey' => 'k1', 'secret' => '' }, 'auth_required', 'an empty secret', "the $SECRETPATH option");
refused({ 'feature' => { 'secrets' => { 'active' => 0 } } }, 'auth_required', 'secrets off');

for my $case (
  [{ 'apikey' => 'k1', 'secret' => 's1' }, 'both credentials'],
  [{ 'auth' => undef }, 'auth undef'],
  [{ 'test' => { 'active' => 1 } }, 'the test option'],
  [{ 'feature' => { 'test' => { 'active' => 1 } } }, 'the test feature'],
  [{ 'feature' => { 'secrets' => { 'active' => 1 } } }, 'the secrets feature'],
) {
  my $opts = eval { construct($case->[0]) };
  ok(defined $opts, 'exempt: ' . $case->[1]) or diag("$@");
}

for my $case (
  [{ 'server' => 'sandbox' }, 'https://sandbox.example.test', 'a name'],
  [{ 'server' => 'production' }, 'https://eu.api.example.test', 'a templated name'],
  [{ 'server' => 'sandbox', 'base' => 'http://localhost:9000' }, 'http://localhost:9000', 'base wins'],
  [{}, 'https://eu.api.example.test', 'no server'],
  [{ 'server' => { 'region' => 'us' } }, 'https://us.api.example.test', 'the map form'],
) {
  my $opts = construct({ %{ $case->[0] }, 'auth' => undef });
  is($opts->{base}, $case->[1], 'server: ' . $case->[2]);
}

refused({ 'auth' => undef, 'server' => 'prod' }, 'server_unknown', 'an unknown server',
  "'prod'", 'production, sandbox');
refused({ 'auth' => undef, 'server' => 'prod', 'test' => { 'active' => 1 } }, 'server_unknown',
  'an unknown server in test mode');

refused({ 'auth' => undef, 'feature' => { 'nosuch' => { 'active' => 1 } } }, 'feature_unknown',
  'an unknown feature', "no feature is named 'nosuch'", 'the SDK generates secrets, test');
refused({ 'auth' => undef, 'feature' => [{ 'name' => 'nosuch', 'active' => 1 }] }, 'feature_unknown',
  'an unknown feature in the list form', "'nosuch'");
refused({ 'feature' => { 'nosuch' => { 'active' => 1 }, 'secrets' => { 'active' => 1 } } },
  'feature_unknown', 'an unknown feature beside the secrets exemption', "'nosuch'");
refused({ 'auth' => undef, 'clean' => { 'values' => 'nosuch' },
  'feature' => { 'nosuch' => { 'active' => 1 } } }, 'feature_unknown', 'an unknown feature, cleaned',
  "no feature is named '[redacted]'");

refused({ 'auth' => undef, 'base' => { 'zz' => 'ZZVALUE1' } }, 'options_invalid', 'an invalid option',
  ProjectNameTestRunner::path_of('base'), 'ZZVALUE1');
{
  my $opts = eval { construct({ 'apikey' => 'ZZSECRET1', 'secret' => 's1',
    'base' => { 'zz' => 'ZZSECRET1' } }) };
  my $err = $@;
  is(ref $err ? $err->{code} : '', 'options_invalid', 'an invalid option holding a credential is refused');
  unlike("$err" . (ref $err ? $err->{msg} : ''), qr/ZZSECRET1/, 'an invalid option is refused cleaned');
}

{
  package ConstructionCarrier;
  sub new { return bless {}, shift }
  sub get_name { return 'nosuch' }
}

for my $case (
  [{ 'feature' => { 'nosuch' => { 'active' => 0 } } }, 'an unknown inactive feature'],
  [{ 'feature' => { 'nosuch' => {} } }, 'an unknown feature with no active flag'],
) {
  my $opts = eval { construct({ %{ $case->[0] }, 'auth' => undef }) };
  ok(defined $opts, $case->[1] . ' constructs') or diag("$@");
}

{
  my $carried = { 'auth' => undef, 'feature' => { 'nosuch' => { 'active' => 1 } },
    'extend' => [ConstructionCarrier->new] };
  if (defined ProjectNameSchema::option()->{extend}{retired}) {
    refused($carried, 'option_retired', 'a retired extend', 'the extend option is retired');
  }
  else {
    my $opts = eval { construct($carried) };
    ok(defined $opts, 'a name an extend instance carries constructs') or diag("$@");
  }
}

# A write into the options a client exposes, or into its root context's, at
# any depth, reaches neither a request nor options_map, and neither takes a
# new map.
{
  my @sent;
  my $fetcher = sub {
    my (undef, $fullurl, $fetchdef) = @_;
    my $given = (ref $fetchdef eq 'HASH' && ref $fetchdef->{headers} eq 'HASH') ? $fetchdef->{headers} : {};
    push @sent, { 'url' => "$fullurl", 'headers' => { map { lc($_) => $given->{$_} } keys %$given } };
    return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => {}, 'json' => sub { {} }, 'body' => '{}' },
      undef);
  };
  my ($before, $after) = ('http://before.example.test', 'http://after.example.test');
  my $hpath = ProjectNameTestRunner::path_of('headers') . '.x-written';
  my $bpath = ProjectNameTestRunner::path_of('base');
  my $written = ProjectNameTestRunner::at_path({ 'base' => $after, 'headers' => { 'x-written' => 'written' } });
  my $assign = sub {
    my ($slot, $holder) = @_;
    my $old = $holder->{options};
    ok(!eval { $holder->{options} = $written; 1 }, "options written: $slot takes no new map");
    like("$@", qr/read-only/, "options written: $slot refuses the map as read-only");
    return $old;
  };
  for my $case (
    ['a header added inside the headers map', $hpath, 'written',
      sub { Voxgig::Struct::setpath($_[0]{options}, $hpath, 'written'); $_[0]{options} }],
    ['base replaced', $bpath, $after,
      sub { Voxgig::Struct::setpath($_[0]{options}, $bpath, $after); $_[0]{options} }],
    ['a header added inside the root context headers map', $hpath, 'written', sub {
      my $root = $_[0]->get_root_ctx;
      Voxgig::Struct::setpath($root->{options}, $hpath, 'written');
      $root->{options};
    }],
    ['the root context base replaced', $bpath, $after, sub {
      my $root = $_[0]->get_root_ctx;
      Voxgig::Struct::setpath($root->{options}, $bpath, $after);
      $root->{options};
    }],
    ['a new map assigned', $bpath, $before, sub { $assign->('the client', $_[0]) }],
    ['a new map assigned to the root context', $bpath, $before,
      sub { $assign->('the root context', $_[0]->get_root_ctx) }],
  ) {
    my ($label, $path, $value, $write) = @$case;
    my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ 'auth' => undef, 'base' => $before,
      'headers' => { 'x-kept' => 'kept' }, 'utility' => { 'fetcher' => $fetcher } }));
    my $map = $write->($client);
    is(Voxgig::Struct::getpath($map, $path), $value, "options written: $label, in place");
    @sent = ();
    my $res = $client->direct({ 'path' => '/written', 'method' => 'GET' });
    ok(ref $res eq 'HASH' && $res->{ok}, "options written: $label, the request succeeds")
      or diag(ref $res eq 'HASH' ? "$res->{err}" : 'no result');
    my $req = $sent[0] || { 'url' => '', 'headers' => {} };
    is($req->{url}, "$before/written", "options written: $label, the request goes to the base built with");
    is($req->{headers}{'x-kept'}, 'kept', "options written: $label, the header built with is sent");
    ok(!exists $req->{headers}{'x-written'}, "options written: $label, no header written in is sent");
    my $read = ProjectNameTestRunner::at_home($client->options_map());
    is($read->{base}, $before, "options written: $label, options_map reads the base built with");
    ok(!exists $read->{headers}{'x-written'}, "options written: $label, options_map reads no header written in");
  }
}


# A client built with no credential, outside test mode, as this SDK's config
# describes it: created, with its one request carrying none, unless the
# project requires the credential, when construction is refused.
SKIP: {
  my $config = ProjectNameConfig::make_config();
  my $options = $CONFIGURED;
  my $schemes = Voxgig::Struct::islist($config->{schemes}) ? $config->{schemes} : [];
  my $scheme = Voxgig::Struct::ismap($schemes->[0]) ? $schemes->[0] : {};
  my $credential = Voxgig::Struct::islist($scheme->{credential}) ? $scheme->{credential}
    : Voxgig::Struct::islist($config->{credential}) ? $config->{credential} : [];
  my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth}
    : Voxgig::Struct::ismap($options->{auth}) ? $options->{auth} : {};
  skip 'keyless: skipped, the first scheme signs, which the hmac feature does', 1
    if defined $scheme->{kind} && !ref $scheme->{kind} && 'hmac' eq $scheme->{kind};
  skip "keyless: skipped, this SDK's config sets a credential", 1
    if grep { defined $options->{$_} && !ref $options->{$_} && '' ne $options->{$_} } qw(apikey secret);

  my @sent;
  my $fetcher = sub {
    my (undef, $fullurl, $fetchdef) = @_;
    my $given = (ref $fetchdef eq 'HASH' && ref $fetchdef->{headers} eq 'HASH') ? $fetchdef->{headers} : {};
    push @sent, { 'url' => "$fullurl",
      'headers' => { map { lc($_) => (defined $given->{$_} ? "$given->{$_}" : '') } keys %$given } };
    return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => {}, 'json' => sub { {} }, 'body' => '{}' },
      undef);
  };
  my $opts = { 'base' => 'https://keyless.example.test', 'utility' => { 'fetcher' => $fetcher } };
  my $passed = 1;

  if (@$credential) {
    my $client = eval { ProjectNameSDK->new(ProjectNameTestRunner::at_path($opts)) };
    my $err = $@;
    ok(!defined $client, 'keyless: construction without the credential fails') or $passed = 0;
    is(ref $err ? $err->{code} : '', 'auth_required', 'keyless: the error carries auth_required') or $passed = 0;
    for my $word (@$credential, $AUTHOFF) {
      like("$err", qr/\Q$word\E/, "keyless: the error names $word") or $passed = 0;
    }
    is(scalar @sent, 0, 'keyless: a refused client sends nothing') or $passed = 0;
    note('keyless: refused without ' . join(', ', @$credential)) if $passed;
  }
  else {
    my $client = eval { ProjectNameSDK->new(ProjectNameTestRunner::at_path($opts)) };
    ok(defined $client, 'keyless: a client without a credential is created') or diag("$@");
    skip 'keyless: the client was refused', 1 unless defined $client;
    my $res = $client->direct({ 'path' => '/keyless', 'method' => 'GET' });
    ok(ref $res eq 'HASH' && $res->{ok}, 'keyless: the request succeeds')
      or do { $passed = 0; diag(ref $res eq 'HASH' ? "$res->{err}" : 'no result') };
    is(scalar @sent, 1, 'keyless: one request') or $passed = 0;

    my $req = $sent[0] || { 'url' => '', 'headers' => {} };
    my $seen = join(' ', $req->{url}, map { "$_=$req->{headers}{$_}" } sort keys %{ $req->{headers} });
    my $name = defined $auth->{name} && !ref $auth->{name} ? $auth->{name} : '';
    my $where = defined $auth->{in} && !ref $auth->{in} && '' ne $auth->{in} ? $auth->{in} : 'header';
    for my $header ('authorization', 'cookie', ('header' eq $where && '' ne $name ? lc $name : ())) {
      ok(!exists $req->{headers}{$header}, "keyless: no $header header") or do { $passed = 0; diag($seen) };
    }
    ok(!(grep { /^(basic|bearer)\b/i } values %{ $req->{headers} }), 'keyless: no credential header')
      or do { $passed = 0; diag($seen) };
    if ('query' eq $where && '' ne $name) {
      my ($query) = $req->{url} =~ /\?([^#]*)/;
      my @names = map { my $n = (split /=/, $_, 2)[0]; $n =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge; $n }
        split /&/, (defined $query ? $query : '');
      ok(!(grep { $_ eq $name } @names), 'keyless: no credential parameter') or do { $passed = 0; diag($seen) };
    }
    note('keyless: sent 1 request, no credential') if $passed;
  }
}


# The keyless client's request answered 401, through the steps an operation
# takes from its point to its response: the error names the options the
# scheme takes that the client has not set, and only those. With auth
# switched off it says that, and with a credential it reads as it always has.
SKIP: {
  my $config = ProjectNameConfig::make_config();
  my $options = $CONFIGURED;
  my $schemes = Voxgig::Struct::islist($config->{schemes}) ? $config->{schemes} : [];
  my $scheme = Voxgig::Struct::ismap($schemes->[0]) ? $schemes->[0] : {};
  my $credential = Voxgig::Struct::islist($scheme->{credential}) ? $scheme->{credential}
    : Voxgig::Struct::islist($config->{credential}) ? $config->{credential} : [];
  my $needs = Voxgig::Struct::islist($scheme->{needs}) ? $scheme->{needs}
    : Voxgig::Struct::islist($config->{needs}) ? $config->{needs} : [];
  skip 'keyless: skipped, the first scheme signs, which the hmac feature does', 1
    if defined $scheme->{kind} && !ref $scheme->{kind} && 'hmac' eq $scheme->{kind};
  skip "keyless: skipped, this SDK's config sets a credential", 1
    if grep { defined $options->{$_} && !ref $options->{$_} && '' ne $options->{$_} } qw(apikey secret);

  # What the transport was given last, by lower-cased name.
  my %given;
  my $fetcher = sub {
    my (undef, undef, $fetchdef) = @_;
    my $headers = ref $fetchdef eq 'HASH' && ref $fetchdef->{headers} eq 'HASH' ? $fetchdef->{headers} : {};
    %given = map { (lc $_ => "$headers->{$_}") } keys %$headers;
    return ({ 'status' => 401, 'statusText' => 'Unauthorized',
      'headers' => { 'content-type' => 'application/json' }, 'json' => sub { {} }, 'body' => '{}' }, undef);
  };
  my $point = { 'parts' => [], 'args' => { 'params' => [] }, 'params' => [], 'alias' => {}, 'transform' => {} };

  my $answer = sub {
    my ($set) = @_;
    my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path(
      { 'base' => 'https://keyless.example.test', 'utility' => { 'fetcher' => $fetcher }, %$set }));
    my $utility = $client->get_utility;
    my $ctx = $utility->{make_context}->({ 'opname' => 'list', 'point' => $point }, $client->get_root_ctx);
    for my $step (qw(make_spec make_request make_response)) {
      my (undef, $err) = $utility->{$step}->($ctx);
      die $err if defined $err;
    }
    my $err = $ctx->{result} ? $ctx->{result}{err} : undef;
    is(ref $err ? $err->{code} : '', 'request_status', 'keyless 401: the error carries request_status')
      or diag(defined $err ? "$err" : 'no error');
    is($ctx->{result}{status}, 401, 'keyless 401: the status is 401');
    return defined $err ? "$err" : '';
  };

  my $bare = 'request: 401: Unauthorized';
  my $named = join(' and ', @$needs);
  my $unset = sub {
    my @names = @_;
    return ': the ' . join(' and ', @names) . (1 < @names ? ' options are' : ' option is') . ' not set';
  };
  if (!@$credential) {
    is($answer->({}), !@$needs ? $bare : $bare . $unset->(@$needs), 'keyless 401: the error names the options')
      and note('keyless: 401 names ' . (!@$needs ? 'no option' : $named));
    if (1 < @$needs) {
      my @set = @$needs[1 .. $#$needs];
      is($answer->({ map { ProjectNameTestRunner::home_of($_) => 'k1' } @set }), $bare . $unset->($needs->[0]),
        'keyless 401: the error names only the options not set')
        and note('keyless: 401 with ' . join(' and ', @set) . ' set names ' . $needs->[0]);
    }
  }
  if (@$needs) {
    is($answer->({ 'auth' => undef }), $bare . ': auth is switched off for this client',
      'keyless 401: the error says auth is off')
      and note('keyless: 401 with auth off says so');
  }
  my $keyed = $answer->({ map { ProjectNameTestRunner::home_of($_) => 'k1' } (@$needs ? @$needs : ('apikey')) });
  is($keyed, $bare, 'keyless 401: the error with a credential is the bare status')
    and note('keyless: 401 with a credential reads ' . $keyed);
  last SKIP if @$credential;

  # The caller's own header under the scheme's name, its first letter upper
  # case: where it went out, the refusal names no option.
  my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth}
    : Voxgig::Struct::ismap($options->{auth}) ? $options->{auth} : {};
  # The config omits the name where it is the default.
  my $lower = defined $auth->{name} && !ref $auth->{name} ? lc $auth->{name} : @$needs ? 'authorization' : '';
  my $where = defined $auth->{in} && !ref $auth->{in} && '' ne $auth->{in} ? $auth->{in} : 'header';
  if ('header' ne $where || '' eq $lower) {
    note("keyless: 401 with the caller's own header: none, the scheme places no header");
    last SKIP;
  }
  my $own = ucfirst $lower;
  my ($sent, $read, $removed, $passed) = (0, 0, 0, 1);
  for my $off ({}, { 'auth' => undef }) {
    my $said = $answer->({ 'headers' => { $own => 'OWN01' }, %$off });
    if (defined $given{$lower} && 'OWN01' eq $given{$lower}) {
      $sent++;
      is($said, $bare, "keyless 401: $own went out, so the refusal reads bare") ? $read++ : ($passed = 0);
    }
    else {
      $removed++;
      ok(!@$needs || 0 == index($said, $bare . ': '),
        "keyless 401: $own did not go out, so the refusal has an ending") or $passed = 0;
    }
  }
  note("keyless: 401 with the caller's own header: sent $sent, bare $read"
    . ($removed ? ", removed $removed" : '')) if $passed;
}

done_testing();
