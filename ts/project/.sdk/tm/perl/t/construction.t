#!perl
# ProjectName SDK construction
#
# make_options over a config that declares a credential, its servers and its
# features: a client without the credential is refused unless exempt, a server
# is chosen by name, only a generated feature can be switched on, and an
# option set as an earlier release set it is refused, naming what to set now.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Cwd ();
use MIME::Base64 ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

# The options the first scheme binds, a key or user first: what a project
# requiring its credential lists.
my @BOUND = ProjectNameTestRunner::bound();

my $CONFIG = {
  'main' => { 'name' => 'Probe' },
  'feature' => { 'secrets' => {}, 'test' => {} },
  'options' => ProjectNameTestRunner::at_path({
    'base' => 'https://{region}.api.example.test',
    'server' => { 'variable' => { 'region' => 'eu' } },
  }),
  'servers' => [
    { 'name' => 'production', 'url' => 'https://{region}.api.example.test',
      'variables' => { 'region' => 'eu' } },
    { 'name' => 'sandbox', 'url' => 'https://sandbox.example.test' },
  ],
  'credential' => \@BOUND,
};

# The same with station generated beside secrets.
my $STATIONED = { %$CONFIG, 'feature' => { 'secrets' => {}, 'station' => {}, 'test' => {} } };

# What station's adopt path passes where the SDK does not generate station.
sub station {
  my $f = ProjectNameBaseFeature->new;
  $f->{name} = 'station';
  return $f;
}

# The config's options where the generator sets them.
my $CONFIGURED = do {
  my $options = ProjectNameConfig::make_config()->{options};
  ProjectNameTestRunner::at_home(Voxgig::Struct::ismap($options) ? $options : {});
};

# Whether the config itself sets a credential the first scheme reads.
my $KEYED = grep {
  my $val = Voxgig::Struct::getpath($CONFIGURED, $_);
  defined $val && !ref $val && '' ne $val;
} @BOUND;

my $AUTHOFF = 'set ' . ProjectNameTestRunner::path_of('auth.active') . ' to false';
my $OFF = { 'auth' => { 'active' => Voxgig::Struct::JFALSE() } };

# Options holding a value at each of these paths.
sub holding {
  my ($paths, $value) = @_;
  my $opts = {};
  ProjectNameTestRunner::place($opts, $_, $value) for @$paths;
  return $opts;
}

# Set where the test writes them, as the generator places them, unless given as they stand.
our $AS_GIVEN = 0;

# The options make_options makes of these under a config, each at its path.
sub made {
  my ($options, $config) = @_;
  my $client = ProjectNameSDK->test(undef, undef);
  my $utility = $client->get_utility;
  my $ctx = $utility->{make_context}->(
    { 'options' => $options, 'config' => $config // $CONFIG }, undef);
  $ctx->{client} = $client;
  $ctx->{utility} = $utility;
  my $opts = $utility->{make_options}->($ctx);
  return wantarray ? ($opts, $ctx) : $opts;
}

sub construct {
  my ($options, $config) = @_;
  my ($opts, $ctx) = made($AS_GIVEN ? $options : ProjectNameTestRunner::at_path($options), $config);
  $opts = ProjectNameTestRunner::at_home($opts);
  return wantarray ? ($opts, $ctx) : $opts;
}

sub refused {
  my ($options, $code, $label, @words) = @_;
  my $opts = eval { construct($options) };
  my $err = $@;
  ok(!defined $opts, "$label: construction fails");
  is(ref $err ? $err->{code} : '', $code, "$label: the error carries $code");
  like("$err", qr/\Q$_\E/, "$label: the error names $_") for @words;
  return;
}

SKIP: {
  skip 'auth required: this SDK binds no credential', 1 unless @BOUND;
  my $named = join(' and ', @BOUND) . (1 < @BOUND ? ' options' : ' option');
  refused({}, 'auth_required', 'no credential', "set the $named", $AUTHOFF);
  if (1 < @BOUND) {
    refused(holding([$BOUND[0]], 'k1'), 'auth_required', 'the first alone', "set the $BOUND[1] option,");
    my $empty = holding([$BOUND[0]], 'k1');
    ProjectNameTestRunner::place($empty, $BOUND[1], '');
    refused($empty, 'auth_required', 'an empty second', "set the $BOUND[1] option,");
  }
  refused({ 'feature' => { 'secrets' => { 'active' => 0 } } }, 'auth_required', 'secrets off');
  refused({ 'feature' => { 'station' => { 'active' => 0 } } }, 'auth_required', 'station off');

  for my $case (
    [holding(\@BOUND, 'k1'), 'the credential'],
    [$OFF, 'auth switched off'],
    [{ 'test' => { 'active' => 1 } }, 'the test option'],
    [{ 'feature' => { 'test' => { 'active' => 1 } } }, 'the test feature'],
    [{ 'feature' => { 'secrets' => { 'active' => 1 } } }, 'the secrets feature'],
  ) {
    my $opts = eval { construct($case->[0]) };
    ok(defined $opts, 'exempt: ' . $case->[1]) or diag("$@");
  }
  refused({ 'clean' => { 'values' => ['credential'] } }, 'auth_required', 'a refusal, cleaned',
    'requires a [redacted]');
}

# Station places the credential at the transport, as secrets does: generated,
# or carried by an extend instance, which is how station adopts a client.
SKIP: {
  skip 'station: this SDK binds no credential', 1 unless @BOUND;
  my $opts = eval { construct({ 'feature' => { 'station' => { 'active' => 1 } } }, $STATIONED) };
  ok(defined $opts, 'exempt: a generated station') or diag("$@");
  $opts = eval { construct({ 'feature' => { 'station' => { 'active' => 0 } } }, $STATIONED) };
  my $err = $@;
  is(ref $err ? $err->{code} : '', 'auth_required', 'a generated station off is no exemption');
  refused({ 'feature' => { 'station' => { 'active' => 1 } } }, 'feature_unknown',
    'station neither generated nor carried', "no feature is named 'station'");
  unless (defined ProjectNameSchema::option()->{extend}{retired}) {
    $opts = eval { construct({ 'feature' => { 'station' => { 'active' => 1 } }, 'extend' => [station()] }) };
    ok(defined $opts, 'exempt: a carried station') or diag("$@");
  }
}

for my $case (
  [{ 'server' => { 'name' => 'sandbox' } }, 'https://sandbox.example.test', 'a name'],
  [{ 'server' => { 'name' => 'production' } }, 'https://eu.api.example.test', 'a templated name'],
  [{ 'server' => { 'name' => 'sandbox' }, 'base' => 'http://localhost:9000' }, 'http://localhost:9000',
    'base wins'],
  [{}, 'https://eu.api.example.test', 'no server'],
  [{ 'server' => { 'variable' => { 'region' => 'us' } } }, 'https://us.api.example.test', 'its variables'],
) {
  my $opts = construct({ %{ $case->[0] }, %$OFF });
  is($opts->{base}, $case->[1], 'server: ' . $case->[2]);
}

refused({ %$OFF, 'server' => { 'name' => 'prod' } }, 'server_unknown', 'an unknown server',
  "'prod'", 'production, sandbox');
refused({ %$OFF, 'server' => { 'name' => 'prod' }, 'test' => { 'active' => 1 } }, 'server_unknown',
  'an unknown server in test mode');
refused({ %$OFF, 'server' => { 'name' => 5 } }, 'options_invalid', 'a server name of another type',
  ProjectNameTestRunner::path_of('server.name'));

# A variable no one fills is refused, naming where to set it; test mode fills it.
{
  my $config = { %$CONFIG, 'servers' => [
    { 'name' => 'edge', 'url' => 'https://{zone}.edge.example.test', 'variables' => { 'zone' => '' } },
  ] };
  my $opts = eval { construct({ %$OFF, 'server' => { 'name' => 'edge' }, 'test' => { 'active' => 1 } },
    $config) };
  is(ref $opts ? $opts->{base} : "$@", 'https://test-zone.edge.example.test',
    'server: test mode fills a variable no one set');
  my $built = eval { construct({ %$OFF, 'server' => { 'name' => 'edge' } }, $config) };
  my $err = $@;
  is(ref $err ? $err->{code} : '', 'server_var_required', 'server: a variable no one fills is refused');
  like("$err", qr/\QProbe: the server variable 'zone' is required: the API base URL is \E
    \Q'https:\/\/{zone}.edge.example.test' \E\xe2\x80\x94\Q pass \E/x,
    'server: the refusal names the variable and the URL');
  like("$err", qr/\Q{ zone: '...' } } } in the SDK options\E/, 'server: the refusal says where to set it');
}

refused({ %$OFF, 'feature' => { 'nosuch' => { 'active' => 1 } } }, 'feature_unknown',
  'an unknown feature', "no feature is named 'nosuch'", 'the SDK generates secrets, test');
refused({ %$OFF, 'feature' => [{ 'name' => 'nosuch', 'active' => 1 }] }, 'feature_unknown',
  'an unknown feature in the list form', "'nosuch'");
refused({ 'feature' => { 'nosuch' => { 'active' => 1 }, 'secrets' => { 'active' => 1 } } },
  'feature_unknown', 'an unknown feature beside the secrets exemption', "'nosuch'");
refused({ %$OFF, 'clean' => { 'values' => ['nosuch'] },
  'feature' => { 'nosuch' => { 'active' => 1 } } }, 'feature_unknown', 'an unknown feature, cleaned',
  "no feature is named '[redacted]'");

refused({ %$OFF, 'base' => { 'zz' => 'ZZVALUE1' } }, 'options_invalid', 'an invalid option',
  ProjectNameTestRunner::path_of('base'), 'ZZVALUE1');
{
  # The credential where this SDK binds one, else a value registered as secret.
  my $given = @BOUND ? holding([$BOUND[0]], 'ZZSECRET1') : { 'clean' => { 'values' => ['ZZSECRET1'] } };
  my $opts = eval { construct({ %$OFF, %$given, 'base' => { 'zz' => 'ZZSECRET1' } }) };
  my $err = $@;
  is(ref $err ? $err->{code} : '', 'options_invalid', 'an invalid option holding a secret is refused');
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
  my $opts = eval { construct({ %{ $case->[0] }, %$OFF }) };
  ok(defined $opts, $case->[1] . ' constructs') or diag("$@");
}

{
  my $carried = { %$OFF, 'feature' => { 'nosuch' => { 'active' => 1 } },
    'extend' => [ConstructionCarrier->new] };
  if (defined ProjectNameSchema::option()->{extend}{retired}) {
    refused($carried, 'option_retired', 'a retired extend', 'the extend option is retired');
  }
  else {
    my $opts = eval { construct($carried) };
    ok(defined $opts, 'a name an extend instance carries constructs') or diag("$@");
    refused({ %$OFF, 'extend' => 'x' }, 'options_invalid', 'an extend that is no list',
      ProjectNameTestRunner::path_of('extend'));
  }
}


# An option set where, or as, an earlier release set it is refused before
# validation, naming what to set now: each the option table records. The
# paths are this SDK's own, so the options go as given.
{
  my $table = ProjectNameSchema::option();
  my @entries = map { +{ %{ $table->{$_} }, 'id' => $_ } } sort keys %$table;
  my $says = sub {
    my ($options, $code, $at, $text, $label) = @_;
    local $AS_GIVEN = 1;
    refused($options, $code, $label, "Probe: the $at option $text");
  };

  # Where an option was set: each option now set from there, by path.
  my %moved;
  for my $entry (grep { $_->{active} } @entries) {
    push @{ $moved{$_} }, $entry->{path} for @{ $entry->{was} || [] };
  }
  for my $was (sort keys %moved) {
    my $now = join(' or ', sort @{ $moved{$was} });
    $says->(holding([$was], 'x1'), 'option_moved', $was, "has moved: set $now instead",
      "moved: $was");
  }
  my ($shared) = grep { 1 < @{ $moved{$_} } } sort keys %moved;
  note('moved: ' . (defined $shared ? "$shared names " . join(' and ', sort @{ $moved{$shared} })
    : 'no earlier path names two options'));

  for my $entry (grep { defined $_->{retired} } @entries) {
    $says->(holding([$entry->{path}], 'x1'), 'option_retired', $entry->{path},
      "is retired: $entry->{retired}", "retired: $entry->{path}");
  }

  # A credential no scheme reads, at its path or a former path no active
  # option lists, with the reason of the first such option by id.
  my %unused;
  for my $entry (grep { defined $_->{unused} } @entries) {
    for my $at ($entry->{path}, @{ $entry->{was} || [] }) {
      $unused{$at} //= $entry->{unused} unless $moved{$at};
    }
  }
  for my $at (sort keys %unused) {
    $says->(holding([$at], 'x1'), 'option_unused', $at, "is not used: $unused{$at}",
      "unused: $at");
  }
  note('unused: ' . (%unused ? join(', ', sort keys %unused) : 'no option goes unread'));

  # A value of the kind each option took before.
  my %former = (
    'null' => undef, 'string' => 'one,2', 'number' => 20, 'boolean' => Voxgig::Struct::JTRUE(),
    'list' => ['one'], 'map' => { 'zz' => 'x1' },
  );
  for my $entry (grep { Voxgig::Struct::ismap($_->{earlier}) } @entries) {
    my $earlier = $entry->{earlier};
    my $options = {};
    ProjectNameTestRunner::place($options, $earlier->{at}, $former{ $earlier->{from} });
    $says->($options, $earlier->{code}, $earlier->{at}, $earlier->{text},
      "earlier: $earlier->{at} as a $earlier->{from}");
  }
}

# Either switch puts the client in test mode, the mock transport included
# unless the caller switched it off.
{
  my ($opts, $ctx) = construct({ %$OFF, 'test' => { 'active' => 1 } });
  ok(ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{testmode}), 'test.active: test mode');
  ok(ProjectNameHelpers::is_true(Voxgig::Struct::getpath($opts, 'feature.test.active')),
    'test.active: switches the test feature on');
  ($opts) = construct({ %$OFF, 'test' => { 'active' => 1 },
    'feature' => { 'test' => { 'active' => Voxgig::Struct::JFALSE() } } });
  ok(ProjectNameHelpers::is_false(Voxgig::Struct::getpath($opts, 'feature.test.active')),
    'test.active: leaves the test feature off where the caller switched it off');

  my @sent;
  my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ %$OFF, 'test' => { 'active' => 1 },
    'utility' => { 'fetcher' => sub { push @sent, $_[1]; return (undef, undef) } } }));
  ok(grep({ 'test' eq $_->get_name } @{ $client->{features} || [] }),
    'test.active: the client carries the test feature');
}

# A list replaces its default whole: a merge by index would keep the default's tail.
{
  is_deeply(construct({ %$OFF, 'allow' => { 'method' => ['get'] } })->{allow}{method}, ['get'],
    'a list replaces its default');
  is_deeply(construct({ %$OFF, 'clean' => { 'keys' => ['k'] } })->{clean}{keys}, ['k'],
    'a clean list replaces its default');
  my $config = { %$CONFIG, 'options' => { %{ $CONFIG->{options} },
    %{ ProjectNameTestRunner::at_path({ 'allow' => { 'method' => ['GET', 'POST', 'PUT'] } }) } } };
  is_deeply(construct({ %$OFF, 'allow' => { 'method' => ['DELETE'] } }, $config)->{allow}{method},
    ['DELETE'], "a list replaces the project's own");
  is_deeply(construct($OFF, $config)->{allow}{method}, ['GET', 'POST', 'PUT'],
    "the project's own list stands where the caller sets none");
}

# Each map an option with a default sits in: an empty one is filled, and a
# value of another kind is refused, never replaced by the defaults. So is one
# in place of the feature map that test mode switches the mock on in.
{
  my @typed = grep {
    $_->{active} && defined $_->{default} && !Voxgig::Struct::is_jnull($_->{default})
  } ProjectNameOption::entries();
  my %maps;
  for my $entry (@typed) {
    my @keys = split /\./, $entry->{path};
    $maps{ join('.', @keys[0 .. $_]) } = 1 for 0 .. $#keys - 1;
  }
  my @maps = sort keys %maps;
  ok(scalar @maps, "maps: this SDK's table has an option with a default inside a map");

  for my $path (@maps) {
    my $given = {};
    ProjectNameTestRunner::place($given, $path, {});
    ProjectNameTestRunner::place($given, ProjectNameTestRunner::path_of('auth.active'),
      Voxgig::Struct::JFALSE());
    my $out = eval { made($given) };
    ok(defined $out, "maps: an empty $path takes the defaults") or diag("$@");
    for my $entry (grep { 0 == index($_->{path}, "$path.") } @typed) {
      is_deeply(ProjectNameTestRunner::walk($out, $entry->{path}), $entry->{default},
        "maps: $entry->{path} takes its default");
    }
  }

  my @cases;
  for my $path (@maps) {
    for my $value (123, 'x') {
      my $opts = {};
      ProjectNameTestRunner::place($opts, $path, $value);
      push @cases, ["$path as $value", $opts];
    }
  }
  for my $path ($ProjectNameOption::OPTION{feature}{path}, ProjectNameTestRunner::path_of('feature.test')) {
    my $opts = {};
    ProjectNameTestRunner::place($opts, $path, 5);
    ProjectNameTestRunner::place($opts, $ProjectNameOption::OPTION{'test.active'}{path}, 1);
    push @cases, ["$path as 5 in test mode", $opts];
  }
  my $passed = 1;
  for my $case (@cases) {
    my ($label, $opts) = @$case;
    my $out = eval { made($opts) };
    my $err = $@;
    ok(!defined $out, "maps: $label is refused") or $passed = 0;
    is(ref $err ? $err->{code} : '', 'options_invalid', "maps: $label is invalid") or do {
      $passed = 0;
      diag("$err");
    };
  }
  note('construction: refused ' . scalar(@cases) . ' value(s) given where a map is expected') if $passed;
}

# Each scheme the client can choose sends its credential through the options
# its slots bind, and none with auth switched off.
{
  my $config = ProjectNameConfig::make_config();
  my $schemes = Voxgig::Struct::islist($config->{schemes}) ? $config->{schemes} : [];
  my $where = sub { my ($s) = @_; (Voxgig::Struct::ismap($s->{auth}) ? $s->{auth}{in} : undef) || 'header' };
  my $primary = @$schemes ? $where->($schemes->[0]) : 'header';
  my $seen = sub {
    my ($options) = @_;
    my %req;
    my $fetcher = sub {
      my (undef, $fullurl, $fetchdef) = @_;
      my $headers = ref $fetchdef eq 'HASH' && ref $fetchdef->{headers} eq 'HASH' ? $fetchdef->{headers} : {};
      %req = ('url' => "$fullurl", 'headers' => { map { (lc $_ => "$headers->{$_}") } keys %$headers });
      return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => {}, 'json' => sub { {} },
        'body' => '{}' }, undef);
    };
    my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ 'base' => 'https://binding.example.test',
      'utility' => { 'fetcher' => $fetcher }, %$options }));
    my $res = $client->direct({ 'path' => '/binding', 'method' => 'GET' });
    return ref $res eq 'HASH' && $res->{ok} ? \%req : undef;
  };
  my @kinds;
  for my $scheme (@$schemes) {
    my $kind = $scheme->{kind} // '';
    next if 'hmac' eq $kind || $where->($scheme) ne $primary || !Voxgig::Struct::ismap($scheme->{slot});
    my %slot = %{ $scheme->{slot} };
    my $user = $slot{key} // $slot{token} // $slot{user};
    next unless defined $user;
    my $options = { 'auth' => { 'scheme' => $scheme->{name} } };
    ProjectNameTestRunner::place($options, ProjectNameTestRunner::path_of($user), 'BIND01');
    ProjectNameTestRunner::place($options, ProjectNameTestRunner::path_of($slot{pass}), 'PASS01')
      if defined $slot{pass};
    my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth} : {};
    my $value = 'basic' eq $kind ? MIME::Base64::encode_base64('BIND01:PASS01', '') : 'BIND01';
    my $req = $seen->($options);
    my $text = defined $req ? join(' ', $req->{url}, map { "$_=$req->{headers}{$_}" }
      sort keys %{ $req->{headers} }) : '';
    like($text, qr/\Q$value\E/, "binding: the $scheme->{name} scheme sends its credential") or diag($text);
    my $off = $seen->({ %$options, 'auth' => { %{ $options->{auth} }, 'active' => 0 } });
    my $offtext = defined $off ? join(' ', $off->{url}, values %{ $off->{headers} }) : 'no request';
    unlike($offtext, qr/BIND01|\Q$value\E/, "binding: the $scheme->{name} scheme sends none with auth off");
    push @kinds, $kind;
  }
  SKIP: {
    skip 'binding: no scheme of this SDK places a credential where its primary does', 1 unless @kinds;
    note('binding: sent through ' . join(', ', @kinds));
  }
}


# A write into the options a client exposes, or into its root context's, at
# any depth, reaches neither a request nor options, and neither takes a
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
    my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ %$OFF, 'base' => $before,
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
    my $read = ProjectNameTestRunner::at_home($client->options());
    is($read->{base}, $before, "options written: $label, options reads the base built with");
    ok(!exists $read->{headers}{'x-written'}, "options written: $label, options reads no header written in");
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
  skip "keyless: skipped, this SDK's config sets a credential", 1 if $KEYED;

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
  skip "keyless: skipped, this SDK's config sets a credential", 1 if $KEYED;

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
      is($answer->(holding(\@set, 'k1')), $bare . $unset->($needs->[0]),
        'keyless 401: the error names only the options not set')
        and note('keyless: 401 with ' . join(' and ', @set) . ' set names ' . $needs->[0]);
    }
  }
  if (@$needs) {
    is($answer->($OFF), $bare . ': auth is switched off for this client',
      'keyless 401: the error says auth is off')
      and note('keyless: 401 with auth off says so');
  }
  my $keyed = $answer->(@$needs ? holding($needs, 'k1') : ProjectNameTestRunner::credential('k1'));
  is($keyed, $bare, 'keyless 401: the error with a credential is the bare status')
    and note('keyless: 401 with a credential reads ' . $keyed);
  # Station places the credential after the auth step, which leaves no mark.
  if (!defined ProjectNameSchema::option()->{extend}{retired}
    && !(Voxgig::Struct::ismap($config->{feature}) && exists $config->{feature}{station})) {
    is($answer->({ 'feature' => { 'station' => { 'active' => 1 } }, 'extend' => [station()] }), $bare,
      'keyless 401: the error with station active is the bare status')
      and note('keyless: 401 with station active reads bare');
  }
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
  for my $off ({}, $OFF) {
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
