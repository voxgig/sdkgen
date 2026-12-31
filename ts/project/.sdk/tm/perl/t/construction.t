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

# A base of its own, so the client takes the first set, not a server's.
my $BASE = 'https://keyless.example.test';

# This SDK's own config, the sets of schemes a client chooses between, and the first.
my $REAL = ProjectNameConfig::make_config();
my @SETS = grep { Voxgig::Struct::ismap($_) }
  @{ Voxgig::Struct::islist($REAL->{sets}) ? $REAL->{sets} : [] };
my $FIRST = $SETS[0];

sub id_path {
  my ($id) = @_;
  my $entry = ProjectNameTestRunner::option_table()->{$id};
  return Voxgig::Struct::ismap($entry) && defined $entry->{path} ? $entry->{path} : $id;
}

sub listed {
  my ($node, $key) = @_;
  return Voxgig::Struct::ismap($node) && Voxgig::Struct::islist($node->{$key}) ? $node->{$key} : undef;
}

sub schemes_of {
  my ($set) = @_;
  return grep { Voxgig::Struct::ismap($_) } @{ listed($set, 'scheme') // [] };
}

sub scheme_count { my @schemes = schemes_of($_[0]); return scalar @schemes }

sub signing { return scalar grep { 'hmac' eq ($_->{kind} // '') } @_ }

# What the first set is refused without, the options that set it, and whether
# it signs, by path.
my $PRIMARY = listed($REAL, 'schemes') && Voxgig::Struct::ismap($REAL->{schemes}[0]) ? $REAL->{schemes}[0] : undef;
my @FIRST_REQUIRED = defined $FIRST ? map { id_path($_) } @{ listed($FIRST, 'credential') // [] }
  : @{ listed($PRIMARY, 'credential') // listed($REAL, 'credential') // [] };
my @FIRST_NEEDS = defined $FIRST ? map { id_path($_) } @{ listed($FIRST, 'option') // [] }
  : @{ listed($PRIMARY, 'needs') // listed($REAL, 'needs') // [] };
my $FIRST_SIGNS = signing(defined $FIRST ? schemes_of($FIRST) : grep { defined } $PRIMARY);

# The first of the servers the tests declare, by the name this SDK's own has
# where it requires one.
my $NAMED = ProjectNameTestRunner::option_table()->{'server.name'}{example} // 'production';

my $CONFIG = {
  'main' => { 'name' => 'Probe' },
  'feature' => { 'secrets' => {}, 'test' => {} },
  'options' => ProjectNameTestRunner::at_path({
    'base' => 'https://{region}.api.example.test',
    'server' => { 'variable' => { 'region' => 'eu' } },
  }),
  'servers' => [
    { 'name' => $NAMED, 'url' => 'https://{region}.api.example.test',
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

# The active feature that resolves the credential, in these options.
sub resolver {
  my ($options) = @_;
  my ($name) = grep {
    ProjectNameHelpers::is_true(
      Voxgig::Struct::getpath($options, ProjectNameTestRunner::path_of("feature.$_.active")))
  } qw(secrets station);
  return $name;
}

# Why a config that starts such a feature leaves the keyless tests nothing to prove.
sub resolved {
  my $name = resolver(ProjectNameSDK->new(
    ProjectNameTestRunner::at_path({ 'base' => 'https://keyless.example.test', %$OFF }))->options());
  return defined $name ? "keyless: skipped, the $name feature resolves the credential" : undef;
}

# Options holding a value at each of these paths.
sub holding {
  my ($paths, $value) = @_;
  my $opts = {};
  ProjectNameTestRunner::place($opts, $_, $value) for @$paths;
  return $opts;
}

# A header name in lower case, and with its first letter upper case.
sub spellings { return (lc $_[0], ucfirst lc $_[0]) }

# What a request carries: its URL and each header by lower-cased name, a name
# spelled twice joined.
sub lowered {
  my ($fullurl, $fetchdef) = @_;
  my $headers = ref $fetchdef eq 'HASH' && ref $fetchdef->{headers} eq 'HASH' ? $fetchdef->{headers} : {};
  my %lowered;
  push @{ $lowered{lc $_} }, "$headers->{$_}" for sort keys %$headers;
  return { 'url' => "$fullurl", 'headers' => { map { ($_ => join(', ', @{ $lowered{$_} })) } keys %lowered } };
}

# Where a scheme sends its credential, and under what name, which the config
# omits where it is the default.
sub place_of {
  my ($scheme) = @_;
  my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth} : {};
  return ($auth->{in} // 'header', $auth->{name} // 'Authorization');
}

sub scheme_at { return { 'auth' => { 'in' => $_[0], 'name' => $_[1] } } }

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

# The same, given and answered where the generator sets each option. A base or a
# scheme filled in here would replace the config's.
sub construct {
  my ($options, $config) = @_;
  my ($opts, $ctx) = made($AS_GIVEN ? $options : ProjectNameTestRunner::filled(
    ProjectNameTestRunner::as_given($options), map { ProjectNameTestRunner::path_of($_) } 'base', 'auth.scheme'),
    $config);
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
    my $others = join(' and ', @BOUND[1 .. $#BOUND]) . (2 < @BOUND ? ' options' : ' option');
    refused(holding([$BOUND[0]], 'k1'), 'auth_required', 'the first alone', "set the $others,");
    my $empty = holding([$BOUND[0]], 'k1');
    ProjectNameTestRunner::place($empty, $BOUND[1], '');
    refused($empty, 'auth_required', 'an empty second', "set the $others,");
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
  is(resolver(ProjectNameTestRunner::at_path({ 'feature' => { 'station' => { 'active' => 1 } } })), 'station',
    'an active station resolves the credential');
  is(resolver(ProjectNameTestRunner::at_path({ 'feature' => { 'station' => { 'active' => 0 } } })), undef,
    'a station switched off resolves nothing');
}

for my $case (
  [{ 'server' => { 'name' => 'sandbox' } }, 'https://sandbox.example.test', 'a name'],
  [{ 'server' => { 'name' => $NAMED } }, 'https://eu.api.example.test', 'a templated name'],
  [{ 'server' => { 'name' => 'sandbox' }, 'base' => 'http://localhost:9000' }, 'http://localhost:9000',
    'base wins'],
  [{}, 'https://eu.api.example.test', 'no server'],
  [{ 'server' => { 'variable' => { 'region' => 'us' } } }, 'https://us.api.example.test', 'its variables'],
) {
  my $opts = construct({ %{ $case->[0] }, %$OFF });
  is($opts->{base}, $case->[1], 'server: ' . $case->[2]);
}

refused({ %$OFF, 'server' => { 'name' => 'prod' } }, 'server_unknown', 'an unknown server',
  "'prod'", "$NAMED, sandbox");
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

# A client outside test mode has to set a required option, and one of a
# feature's only where it turns the feature on, however it does.
SKIP: {
  my $table = ProjectNameTestRunner::option_table();
  my @required = grep { ProjectNameHelpers::is_true($_->{required}) }
    sort { $a->{slot} <=> $b->{slot} } values %$table;
  skip 'required: this SDK requires no option', 1 unless @required;
  my $true = Voxgig::Struct::JTRUE();
  my $at = sub { return ProjectNameTestRunner::path_of("feature.$_[0].active") };
  my $given = sub {
    my ($on, $testmode) = @_;
    my $opts = ProjectNameTestRunner::as_given({ 'base' => $BASE, %$OFF });
    ProjectNameTestRunner::place($opts, $_, $true)
      for (map { $at->($_) } @$on), ($testmode ? $table->{'test.active'}{path} : ());
    return $opts;
  };
  # The config as a model that turns the feature on leaves it.
  my $switched = sub {
    my ($name) = @_;
    my $config = ProjectNameConfig::make_config();
    my $inside = ProjectNameTestRunner::path_of('feature') . ".$name.";
    my $path = $at->($name);
    ProjectNameTestRunner::place($config, 0 == index($path, $inside)
      ? "feature.$name.options." . substr($path, length $inside) : "options.$path", $true);
    return $config;
  };

  # A test client is refused for none, and shows which start with no value.
  my %seen;
  my @names = grep { defined $_ && 'test' ne $_ && !$seen{$_}++ } map { $_->{feature} } @required;
  my $held = made($given->(\@names, 1), $REAL);
  my @unset = grep {
    my $val = ProjectNameTestRunner::walk($held, $_->{path});
    !defined $val || Voxgig::Struct::is_jnull($val) || (!ref $val && '' eq $val);
  } @required;
  my $starts = made($given->([], 1), $REAL);
  my @own = grep { ProjectNameHelpers::is_true(ProjectNameTestRunner::walk($starts, $at->($_))) } @names;
  my ($refused, $created) = (0, 0);
  my $judge = sub {
    my ($options, $on, $label, $config) = @_;
    my ($want) = grep {
      my $name = $_->{feature};
      !defined $name || grep { $name eq $_ } @$on;
    } @unset;
    my $made = eval { made($options, $config // $REAL) };
    my $err = $@;
    if (!defined $want) {
      ok(defined $made, "required: $label constructs") or diag("$err");
      $created++;
      return;
    }
    is(ref $err ? $err->{code} : '', 'option_required', "required: $label is refused") or diag("$err");
    like("$err", qr/: the \Q$want->{path}\E option is required/, "required: $label is told of $want->{path}");
    $refused++;
  };

  $judge->($given->([]), \@own, 'a client given nothing');
  for my $name (@names) {
    my @others = grep { $name ne $_ } @own;
    my $off = $given->([]);
    ProjectNameTestRunner::place($off, $at->($name), Voxgig::Struct::JFALSE());
    $judge->($given->([$name]), [@others, $name], "a client with $name on");
    $judge->($given->([]), [@others, $name], "a client of a config with $name on", $switched->($name));
    $judge->($off, \@others, "a client with $name off");
    $judge->($off, \@others, "a client that turns the config's $name off", $switched->($name));
    next unless $at->($name) eq ProjectNameTestRunner::path_of('feature') . ".$name.active";
    my $listed = $given->([]);
    ProjectNameTestRunner::place($listed, ProjectNameTestRunner::path_of('feature'),
      [{ 'name' => $name, 'active' => $true }], 1);
    $judge->($listed, [@others, $name], "a client that lists $name");
  }
  note("required: refused $refused client(s), created $created with its feature off");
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
    %{ ProjectNameTestRunner::as_given({ 'allow' => { 'method' => ['GET', 'POST', 'PUT'] } }) } } };
  is_deeply(construct({ %$OFF, 'allow' => { 'method' => ['DELETE'] } }, $config)->{allow}{method},
    ['DELETE'], "a list replaces the project's own");
  is_deeply(construct($OFF, $config)->{allow}{method}, ['GET', 'POST', 'PUT'],
    "the project's own list stands where the caller sets none");
}

# A feature that starts has the settings the model gives it, whether its switch
# alone is given or the model starts it, and wherever this SDK sets the switch.
{
  my $features = Voxgig::Struct::ismap($REAL->{feature}) ? $REAL->{feature} : {};
  my ($held, %lost) = (0);
  for my $on (undef, sort keys %$features) {
    my $given = ProjectNameTestRunner::as_given({ 'base' => $BASE, %$OFF });
    ProjectNameTestRunner::place($given, ProjectNameTestRunner::path_of("feature.$on.active"),
      Voxgig::Struct::JTRUE()) if defined $on;
    my $options = ProjectNameTestRunner::filled($given);
    my $out = made($options, $REAL);
    for my $name (sort keys %$features) {
      next unless ProjectNameHelpers::is_true(
        ProjectNameTestRunner::walk($out, ProjectNameTestRunner::path_of("feature.$name.active")));
      my $own = $features->{$name}{options} || {};
      for my $key (grep { 'active' ne $_ } sort keys %$own) {
        my $path = ProjectNameTestRunner::path_of('feature') . ".$name.$key";
        next if defined ProjectNameTestRunner::walk($options, $path);
        my ($want, $got) = map { Voxgig::Struct::jsonify($_) } $own->{$key}, ProjectNameTestRunner::walk($out, $path);
        $lost{"$path: $got"} = 1 if $want ne $got;
        $held++;
      }
    }
  }
  is(join(', ', sort keys %lost), '', "features: a feature that starts has the model's settings");
  note("features: a client held $held setting(s) of the model");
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

# Each scheme a set sends alone, placing a credential, sends it through the
# options its slots bind, wherever this SDK sets them, and none with auth off.
{
  my @placing = grep { my $kind = $_->{kind} // ''; grep { $kind eq $_ } qw(apikey bearer basic) }
    map { (schemes_of($_))[0] } grep { 1 == scheme_count($_) } @SETS;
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
  for my $scheme (@placing) {
    my $kind = $scheme->{kind} // '';
    next unless Voxgig::Struct::ismap($scheme->{slot});
    my %slot = %{ $scheme->{slot} };
    my $user = $slot{key} // $slot{token} // $slot{user};
    next unless defined $user;
    my $options = '' eq ($scheme->{name} // '') ? {} : { 'auth' => { 'scheme' => $scheme->{name} } };
    ProjectNameTestRunner::place($options, ProjectNameTestRunner::path_of($user), 'BIND01');
    ProjectNameTestRunner::place($options, ProjectNameTestRunner::path_of($slot{pass}), 'PASS01')
      if defined $slot{pass};
    my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth} : {};
    my $value = 'basic' eq $kind ? MIME::Base64::encode_base64('BIND01:PASS01', '') : 'BIND01';
    my $req = $seen->($options);
    my $text = defined $req ? join(' ', $req->{url}, map { "$_=$req->{headers}{$_}" }
      sort keys %{ $req->{headers} }) : '';
    like($text, qr/\Q$value\E/, "binding: the $scheme->{name} scheme sends its credential") or diag($text);
    my $off = $seen->({ %$options, 'auth' => { %{ $options->{auth} // {} }, 'active' => 0 } });
    my $offtext = defined $off ? join(' ', $off->{url}, values %{ $off->{headers} }) : 'no request';
    unlike($offtext, qr/BIND01|\Q$value\E/, "binding: the $scheme->{name} scheme sends none with auth off");
    push @kinds, $kind;
  }
  SKIP: {
    skip 'binding: this SDK declares no scheme placing a credential that a set sends alone', 1 unless @kinds;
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
      'path' => { 'prefix' => '', 'suffix' => '' }, 'headers' => { 'x-kept' => 'kept' },
      'utility' => { 'fetcher' => $fetcher } }));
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
  my $credential = \@FIRST_REQUIRED;
  my @placing = grep { 'hmac' ne ($_->{kind} // '') } defined $FIRST ? schemes_of($FIRST)
    : ({ 'auth' => Voxgig::Struct::ismap($CONFIGURED->{auth}) ? $CONFIGURED->{auth} : {} });
  skip 'keyless: skipped, the first scheme signs, which the hmac feature does', 1 if $FIRST_SIGNS;
  my $why = resolved();
  skip $why, 1 if defined $why;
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
  my $opts = { 'base' => $BASE, 'utility' => { 'fetcher' => $fetcher } };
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
    for my $scheme (@placing) {
      my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth} : {};
      my $name = defined $auth->{name} && !ref $auth->{name} ? $auth->{name} : '';
      my $where = defined $auth->{in} && !ref $auth->{in} && '' ne $auth->{in} ? $auth->{in} : 'header';
      for my $header ('authorization', 'cookie', ('header' eq $where && '' ne $name ? lc $name : ())) {
        ok(!exists $req->{headers}{$header}, "keyless: no $header header") or do { $passed = 0; diag($seen) };
      }
      if ('query' eq $where && '' ne $name) {
        my ($query) = $req->{url} =~ /\?([^#]*)/;
        my @names = map { my $n = (split /=/, $_, 2)[0]; $n =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge; $n }
          split /&/, (defined $query ? $query : '');
        ok(!(grep { $_ eq $name } @names), 'keyless: no credential parameter') or do { $passed = 0; diag($seen) };
      }
    }
    ok(!(grep { /^(basic|bearer)\b/i } values %{ $req->{headers} }), 'keyless: no credential header')
      or do { $passed = 0; diag($seen) };
    note('keyless: sent 1 request, no credential') if $passed;
  }
}


# What an unauthorized answer says where the first set lacks these options, and
# the feature that would place a credential for one of its schemes.
sub unset {
  my @names = @_;
  my $listed = 1 < @names ? join(', ', @names[0 .. $#names - 1]) . " and $names[-1]" : $names[0];
  my $said = ": the $listed" . (1 < @names ? ' options are' : ' option is') . ' not set';
  my %lacks = map { ($_ => 1) } @names;
  for my $scheme (grep { defined $_->{feature} } schemes_of($FIRST)) {
    next unless grep { $lacks{ id_path($_) } } ProjectNameTestRunner::slot_ids($scheme);
    return $said . (1 < @names ? ', and' : ' and') . " the $scheme->{feature} feature is not active";
  }
  return $said;
}

# The keyless client's request answered 401, through the steps an operation
# takes from its point to its response: the error names the options the
# scheme takes that the client has not set, and only those. With auth
# switched off it says that, and with a credential it reads as it always has.
SKIP: {
  my $config = $REAL;
  my $credential = \@FIRST_REQUIRED;
  my $needs = \@FIRST_NEEDS;
  skip 'keyless: skipped, the first scheme signs, which the hmac feature does', 1 if $FIRST_SIGNS;
  my $why = resolved();
  skip $why, 1 if defined $why;
  skip "keyless: skipped, this SDK's config sets a credential", 1 if $KEYED;

  my $answer = sub { return (answer_401($_[0]))[2] };

  my $bare = 'request: 401: Unauthorized';
  my $named = join(' and ', @$needs);
  if (!@$credential) {
    is($answer->({}), !@$needs ? $bare : $bare . unset(@$needs), 'keyless 401: the error names the options')
      and note('keyless: 401 names ' . (!@$needs ? 'no option' : $named));
    if (1 < @$needs) {
      my @set = @$needs[1 .. $#$needs];
      is($answer->(holding(\@set, 'k1')), $bare . unset($needs->[0]),
        'keyless 401: the error names only the options not set')
        and note('keyless: 401 with ' . join(' and ', @set) . ' set names ' . $needs->[0]);
    }
  }
  if (@$needs) {
    is($answer->($OFF), $bare . ': auth is switched off for this client',
      'keyless 401: the error says auth is off')
      and note('keyless: 401 with auth off says so');
  }
  my $keys = @$needs ? holding($needs, 'k1') : ProjectNameTestRunner::credential('k1');
  my $keyed = $answer->($keys);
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

  # What the caller sets under the scheme's name goes out where the client
  # places no credential and gives way to the one it places, once either way,
  # and the refusal names no option. A set of several schemes has no one name.
  my @first = defined $FIRST ? schemes_of($FIRST) : { 'auth' => $CONFIGURED->{auth} };
  if (1 != @first || (!@$needs && !defined(($first[0]{auth} // {})->{name}))) {
    note("keyless: 401 with the caller's own credential: none, the first set has no one name");
    last SKIP;
  }
  my ($where) = place_of($first[0]);
  my ($sent, $replaced, $read) = (0, 0, 0);
  for my $way (ways($first[0], 'OWN01')) {
    for my $case (['no credential', {}], ['auth off', $OFF], ['a credential', $keys]) {
      my ($label, $opts) = @$case;
      my (undef, $wire, $said) = answer_401({ %$opts, %$way }, $first[0]);
      my $value = carried($wire, $first[0]) // '';
      my $which = shown($way) . " with $label";
      if ('a credential' eq $label) {
        ok('' ne $value && $value !~ /OWN01|, /, "keyless 401: $which: replaced") ? $replaced++ : diag(shown($wire));
      }
      else {
        is($value, 'OWN01', "keyless 401: $which: sent") ? $sent++ : diag(shown($wire));
      }
      is($said, $bare, "keyless 401: $which: reads bare") and $read++;
    }
  }
  note("keyless: 401 with the caller's own $where: sent $sent, replaced $replaced, bare $read");
}


# The options a client of this SDK's own config makes, where the generator
# sets each. A base of its own leaves the set to the caller and the values.
sub chose {
  my ($options) = @_;
  my $opts = made(ProjectNameTestRunner::at_path({ 'base' => $BASE, %$options }), $REAL);
  return ProjectNameTestRunner::at_home($opts);
}

sub refused_by {
  my ($options, $code, $label, @words) = @_;
  my $opts = eval { chose($options) };
  my $err = $@;
  ok(!defined $opts, "$label: construction fails");
  is(ref $err ? $err->{code} : '', $code, "$label: the error carries $code") or diag("$err");
  like("$err", qr/\Q$_\E/, "$label: the error names $_") for @words;
  return;
}

sub has_feature {
  my ($name) = @_;
  return Voxgig::Struct::ismap($REAL->{feature}) && defined $REAL->{feature}{$name} ? 1 : 0;
}

# A value for each option a set's schemes read, and the signer on where the
# set signs and this SDK carries it.
sub keys_of {
  my ($set) = @_;
  my $keys = holding([map { id_path($_) } ProjectNameTestRunner::set_ids($set)], 'v1');
  ProjectNameTestRunner::place($keys, ProjectNameTestRunner::path_of('feature.hmac.active'), 1)
    if signing(schemes_of($set)) && has_feature('hmac');
  return $keys;
}

# The options with the secrets and station features off, where this SDK carries
# them: a model that switches one on exempts every client from the refusal.
sub quietly {
  my ($options) = @_;
  ProjectNameTestRunner::place($options, ProjectNameTestRunner::path_of("feature.$_.active"),
    Voxgig::Struct::JFALSE()) for grep { has_feature($_) } qw(secrets station);
  return $options;
}

# Whether a client of a set can be built outside test mode.
sub buildable {
  my ($set) = @_;
  return !signing(schemes_of($set)) || has_feature('hmac') || !@{ listed($set, 'credential') // [] };
}

# A request the server refuses as unauthorized, for a client of these options:
# the client, what it sent, and the message. Its operation declares the
# scheme's name as an argument, which the call's match gives or not, or that of
# the entity whose binary handle makes the call.
sub answer_401 {
  my ($options, $scheme, $match, $held) = @_;
  my $wire;
  my $fetcher = sub {
    $wire = lowered($_[1], $_[2]);
    return ({ 'status' => 401, 'statusText' => 'Unauthorized',
      'headers' => { 'content-type' => 'application/json' }, 'json' => sub { {} }, 'body' => '{}' }, undef);
  };
  my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path(
    { 'base' => $BASE, 'utility' => { 'fetcher' => $fetcher }, %$options }));
  my $utility = $client->get_utility;
  my $args = { 'params' => [] };
  if (defined $scheme) {
    my ($where, $name) = place_of($scheme);
    $args->{$where} = [{ 'name' => $name, 'orig' => $name, 'kind' => $where }];
  }
  my $point = { 'parts' => [], 'args' => $args, 'params' => [], 'alias' => {}, 'transform' => {} };
  my %through = defined $held ? ('match' => $held,
    'ctrl' => { 'transfer' => { 'slot' => '', 'direction' => 'write' } }) : ();
  my $ctx = $utility->{make_context}->({ 'opname' => 'list', 'point' => $point, 'reqmatch' => $match // {}, %through },
    $client->get_root_ctx);
  for my $step (qw(make_spec make_request make_response)) {
    my (undef, $err) = $utility->{$step}->($ctx);
    die $err if defined $err;
  }
  my $err = $ctx->{result} ? $ctx->{result}{err} : undef;
  is(ref $err ? $err->{code} : '', 'request_status', 'a 401: the error carries request_status')
    or diag(defined $err ? "$err" : 'no error');
  is($ctx->{result} ? $ctx->{result}{status} : undef, 401, 'a 401: the status is 401');
  return ($client, $wire, defined $err ? "$err" : '');
}


# A set is named by its schemes' declared names joined by +, in any order; a
# set of one scheme by that name, or by a kind no other scheme has. A name no
# set sends alone, an unknown name and a shared kind are refused, listing the sets.
SKIP: {
  my @named = grep { '' ne ($_->{name} // '') && buildable($_) } @SETS;
  skip 'sets: this SDK declares no named set', 1 unless @named;
  my %unique;
  my @schemes = grep { !$unique{ $_->{name} // '' }++ } map { schemes_of($_) } @SETS;
  my @kinds = map { $_->{kind} // '' } @schemes;
  my $declared = sub { my ($name) = @_; scalar grep { $name eq ($_->{name} // '') } @schemes };
  my $bykind = 0;
  for my $set (@named) {
    my @names = map { $_->{name} // '' } schemes_of($set);
    for my $name ($set->{name}, join('+', reverse @names)) {
      my $opts = eval { chose({ %{ keys_of($set) }, 'auth' => { 'scheme' => $name } }) };
      is(ref $opts ? $opts->{auth}{scheme} : "$@", $set->{name}, "sets: '$name' names the set");
    }
    my ($head) = schemes_of($set);
    my $kind = $head->{kind} // '';
    if (1 == @names && 1 == (grep { $kind eq $_ } @kinds) && !$declared->($kind)) {
      my $opts = eval { chose({ %{ keys_of($set) }, 'auth' => { 'scheme' => $kind } }) };
      is(ref $opts ? $opts->{auth}{scheme} : "$@", $set->{name}, "sets: the kind '$kind' names the set");
      $bykind++;
    }
  }
  refused_by({ 'auth' => { 'scheme' => 'zznoset' } }, 'scheme_unknown', 'sets: an unknown name',
    "'zznoset'", join(', ', map { $_->{name} // '' } @SETS));
  my %alone = map { my ($only) = schemes_of($_); (($only->{name} // '') => 1) } grep { 1 == scheme_count($_) } @SETS;
  my ($inner) = grep { !$alone{ $_->{name} // '' } } @schemes;
  if (defined $inner) {
    my ($holder) = grep { my $set = $_; grep { ($inner->{name} // '') eq ($_->{name} // '') } schemes_of($set) } @SETS;
    refused_by({ 'auth' => { 'scheme' => $inner->{name} } }, 'scheme_unknown',
      'sets: a scheme no set sends alone', "'$inner->{name}'", $holder->{name});
  }
  my ($shared) = grep { my $kind = $_; 1 < (grep { $kind eq $_ } @kinds) && !$declared->($kind) } @kinds;
  if (defined $shared) {
    refused_by({ 'auth' => { 'scheme' => $shared } }, 'scheme_ambiguous', 'sets: a shared kind', "'$shared'");
  }
  note('sets: named ' . scalar(@named) . " set(s), $bykind by kind, refused "
    . (1 + (defined $inner ? 1 : 0) + (defined $shared ? 1 : 0)) . ' name(s)');
}


# With none named, the server in use names the set; else the first set whose
# every option has a value; else the first, sent with what it has.
SKIP: {
  my @usable = grep { buildable($_) } @SETS;
  skip 'sets: this SDK declares one set', 1 if @SETS < 2 || @usable < 2;
  my $met = 0;
  for my $set (@usable) {
    my %given = map { ($_ => 1) } ProjectNameTestRunner::set_ids($set);
    my ($expected) = grep { !grep { !$given{$_} } ProjectNameTestRunner::set_ids($_) } @SETS;
    my $opts = eval { chose(keys_of($set)) };
    is(ref $opts ? $opts->{auth}{scheme} : "$@", $expected->{name}, "sets: the options of '$set->{name}' choose a set");
    $met++ if $expected == $set;
  }
  my $opts = eval { chose({ 'test' => { 'active' => 1 } }) };
  is(ref $opts ? $opts->{auth}{scheme} : "$@", $FIRST->{name}, 'sets: with no values, the first');
  my $byserver = 0;
  for my $server (grep { Voxgig::Struct::ismap($_) && defined $_->{set} } @{ listed($REAL, 'servers') // [] }) {
    my ($set) = grep { $server->{set} eq ($_->{name} // '') } @SETS;
    next unless defined $set && buildable($set);
    my $chosen = eval { chose({ %{ keys_of($set) }, 'server' => { 'name' => $server->{name} } }) };
    is(ref $chosen ? $chosen->{auth}{scheme} : "$@", $set->{name}, "sets: the server '$server->{name}' names its set");
    $byserver++;
  }
  note("sets: chose $met of " . scalar(@usable) . " set(s) by their values, $byserver by the server");
}


# Where the project requires its credential, a client no set of which it can
# send is refused, naming every set that needs one, sets by or and options by
# and; a set the caller names is refused without its own options, by path.
SKIP: {
  my @required = grep { @{ listed($_, 'credential') // [] } } @SETS;
  skip "sets: this SDK's project requires no credential of its first set", 1
    unless @required && defined $FIRST && @{ listed($FIRST, 'credential') // [] };
  my $words = 1 < @required
    ? 'set ' . join(', or ', map { my $set = $_; join(' and ', map { '`' . id_path($_) . '`' } @{ $set->{credential} }) }
      @required)
    : 'set the ' . join(' and ', map { id_path($_) } @{ $FIRST->{credential} }) . ' option';
  refused_by(quietly({}), 'auth_required', 'sets: no set can be sent', $words,
    'set ' . ProjectNameTestRunner::path_of('auth.active') . ' to false');
  my $named = 0;
  for my $set (grep { '' ne ($_->{name} // '') && buildable($_) } @required) {
    refused_by({ %{ quietly({}) }, 'auth' => { 'scheme' => $set->{name} } }, 'auth_required',
      "sets: '$set->{name}' named without its options",
      'set the ' . join(' and ', map { id_path($_) } @{ $set->{credential} }) . ' option');
    my $opts = eval { chose({ %{ quietly(keys_of($set)) }, 'auth' => { 'scheme' => $set->{name} } }) };
    ok(defined $opts, "sets: '$set->{name}' named with its options constructs") or diag("$@");
    $named++;
  }
  note('sets: refused naming ' . scalar(@required) . " set(s), and $named named set(s) without their own options");
}


# auth.name and auth.prefix place the credential of a set of one scheme; a
# set of several places each where the API declares it, and refuses either.
SKIP: {
  my @several = grep { 1 < scheme_count($_) && buildable($_) } @SETS;
  skip 'sets: every set of this SDK holds one scheme', 1 unless @several;
  for my $set (@several) {
    for my $key (qw(name prefix)) {
      refused_by({ %{ keys_of($set) }, 'auth' => { 'scheme' => $set->{name}, $key => 'zz' } }, 'set_placement',
        "sets: auth.$key for '$set->{name}'", "'$set->{name}'", ProjectNameTestRunner::path_of("auth.$key"));
    }
  }
  note('sets: refused auth.name and auth.prefix for ' . scalar(@several) . ' set(s) of several schemes');
}


# A client of these options, and what its one direct call sent.
sub directly {
  my ($options, $args) = @_;
  my @seen;
  my $fetcher = sub {
    push @seen, lowered($_[1], $_[2]);
    return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => {}, 'json' => sub { {} }, 'body' => '{}' },
      undef);
  };
  my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path(
    { %$options, 'base' => $BASE, 'utility' => { 'fetcher' => $fetcher } }));
  my $res = $client->direct({ 'path' => '/probe', 'method' => 'GET', %{ $args // {} } });
  ok(ref $res eq 'HASH' && $res->{ok} && 1 == @seen, 'direct: the one request succeeds')
    or diag(ref $res eq 'HASH' ? "$res->{err}" : 'no result');
  return ($client, $seen[0] // { 'url' => '', 'headers' => {} });
}

# What one request carries under a scheme, where that scheme places it.
sub carried {
  my ($wire, $scheme) = @_;
  my ($where, $name) = place_of($scheme);
  my $decoded = sub { (my $text = $_[0] // '') =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge; return $text };
  my @found;
  if ('query' eq $where) {
    my ($query) = $wire->{url} =~ /\?(.*)/s;
    for my $pair (split /&/, $query // '') {
      my ($key, $val) = split /=/, $pair, 2;
      push @found, $decoded->($val) if $name eq $decoded->($key);
    }
  }
  elsif ('cookie' eq $where) {
    for my $piece (split /;/, $wire->{headers}{cookie} // '') {
      (my $pair = $piece) =~ s/^\s+|\s+$//g;
      my ($key, $val) = split /=/, $pair, 2;
      push @found, $val // '' if $name eq ($key // '');
    }
  }
  elsif (defined $wire->{headers}{lc $name}) {
    push @found, $wire->{headers}{lc $name};
  }
  return @found ? join(', ', @found) : undef;
}

sub formed {
  my ($scheme, $value) = @_;
  my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth} : {};
  my $prefix = 'header' eq ($auth->{in} // 'header') && defined $auth->{prefix} && !ref $auth->{prefix}
    ? $auth->{prefix} : '';
  return '' eq $prefix ? $value : "$prefix $value";
}

# Whether both schemes send under one name in one place.
sub alike {
  my ($one, $two) = map {
    my ($where, $name) = place_of($_);
    "$where:" . ('header' eq $where ? lc $name : $name);
  } @_;
  return $one eq $two;
}

# Where among these schemes of a set those are whose credential goes out: of
# those alike, the last.
sub sending {
  my @schemes = @_;
  return grep { my $i = $_; !grep { alike($schemes[$i], $schemes[$_]) } $i + 1 .. $#schemes } 0 .. $#schemes;
}

# The schemes of a set that no other scheme of it is alike to.
sub unshared {
  my @schemes = schemes_of($_[0]);
  return grep { my $own = $_; !grep { $own != $_ && alike($own, $_) } @schemes } @schemes;
}

# With no feature placing it, each scheme of a set of several sends its own
# options where the API declares it, whether the set is named or chosen by
# its values. Of schemes that share a place the last one's credential is there.
SKIP: {
  my %placing = map { ($_ => 1) } qw(apikey bearer basic);
  my @several = grep { 1 < scheme_count($_) && !grep { !$placing{ $_->{kind} // '' } } schemes_of($_) } @SETS;
  skip 'sets: this SDK declares no set of several schemes that each place a credential', 1 unless @several;
  my $count = 0;
  for my $set (@several) {
    my @schemes = schemes_of($set);
    my @own = map { ["ZZSET${_}A", "ZZSET${_}B"] } 0 .. $#schemes;
    my $keys = { map { %{ ProjectNameTestRunner::credential($own[$_][0],
      'basic' eq ($schemes[$_]{kind} // '') ? $own[$_][1] : undef, $schemes[$_]) } } 0 .. $#schemes };
    my @ways = ({ %$keys, 'auth' => { 'scheme' => $set->{name} } });
    push @ways, $keys if $set->{name} eq (chose($keys)->{auth}{scheme} // '');
    for my $options (@ways) {
      my (undef, $wire) = directly(quietly($options));
      for my $i (sending(@schemes)) {
        my $value = 'basic' eq ($schemes[$i]{kind} // '')
          ? MIME::Base64::encode_base64("$own[$i][0]:$own[$i][1]", '') : $own[$i][0];
        is(carried($wire, $schemes[$i]), formed($schemes[$i], $value), "sets: '$set->{name}' places $schemes[$i]{name}")
          or diag(Voxgig::Struct::jsonify($wire));
        $count++;
      }
    }
  }
  note("sets: placed $count credential(s) of " . scalar(@several)
    . ' set(s) of several schemes, each where its scheme declares it');
}


# The schemes of a set that place a credential, where a signer signs.
sub placers { return grep { 'hmac' ne ($_->{kind} // '') } schemes_of($_[0]) }

# A value as the cleaned copies show it.
sub cleaned {
  my ($client, $value) = @_;
  return shown($client->get_utility->{clean}->($client->get_root_ctx, { 'probe' => $value }));
}

# Whether a value that went out as a credential is one the cleaned copies mask.
sub registered {
  my ($client, $value) = @_;
  return unlike(cleaned($client, $value), qr/\Q$value\E/, "$value is a value to clean");
}

# A key for the first set, which may need no option.
sub first_keys {
  return @FIRST_NEEDS ? holding(\@FIRST_NEEDS, $_[0]) : ProjectNameTestRunner::credential($_[0]);
}


# auth.name moves the credential of a set of one scheme. What the caller sets
# under either name goes out where the client places none, and is a value to
# clean; both names give way to a credential the client places.
SKIP: {
  my @first = placers($FIRST);
  skip 'renamed: the first set of this SDK places no one credential a client could rename', 1
    if 1 != @first || 1 != scheme_count($FIRST) || $KEYED;
  my $why = resolved();
  skip $why, 1 if defined $why;
  my $renamed = 'X-App-Id';
  my @without = ({ 'auth' => { 'name' => $renamed, 'active' => Voxgig::Struct::JFALSE() } });
  push @without, { 'auth' => { 'name' => $renamed } } unless @FIRST_REQUIRED;
  my ($where) = place_of($first[0]);
  my $moved = scheme_at($where, $renamed);
  my ($sent, $replaced) = (0, 0);
  for my $scheme ($first[0], $moved) {
    for my $way (ways($scheme, 'RENAMED01')) {
      my $which = 'renamed: ' . shown($way);
      for my $options (@without) {
        my ($client, $wire) = answer_401({ %$options, %$way }, $scheme);
        $sent++ if is(carried($wire, $scheme), 'RENAMED01', "$which goes out") && registered($client, 'RENAMED01');
      }
      my (undef, $wire) = answer_401(
        { %{ first_keys('KEYED01') }, 'auth' => { 'name' => $renamed }, %$way }, $scheme);
      $replaced++ if unlike(shown($wire), qr/RENAMED01/, "$which gives way to the credential")
        && like(carried($wire, $moved) // '', qr/\A(?:(?!, ).)+\z/, "$which: one credential goes out");
    }
  }
  note("renamed: the caller's $where went out $sent time(s) and gave way $replaced time(s)");
}


# A client's header replaces the default of the same name, so one goes out.
{
  my $defaults = Voxgig::Struct::ismap($CONFIGURED->{headers}) ? $CONFIGURED->{headers} : {};
  for my $own (map { spellings($_) } sort keys %$defaults) {
    my (undef, $wire) = directly({ %$OFF, 'headers' => { $own => 'CLIENT01' } });
    is($wire->{headers}{lc $own}, 'CLIENT01', "default: the client's $own replaces it");
  }
}


# What a call passes under a name, itself or as its operation's argument, goes
# out in place of the client's and of the credential, and the call is not
# changed. A query argument gives way to the credential, and is then no secret.
{
  my ($first) = placers($FIRST);
  my @cases = ([scheme_at('header', 'x-probe-a'), $OFF]);
  push @cases, [$first, $OFF] if defined $first;
  push @cases, [$first, first_keys('KEYED01')] if defined $first && 1 == scheme_count($FIRST);
  my $sent = 0;
  for my $i (0 .. $#cases) {
    my ($scheme, $options) = @{ $cases[$i] };
    my ($where, $name) = place_of($scheme);
    my @clients = ways($scheme, 'CLIENT01');
    my @calls = 'query' ne $where ? reverse ways($scheme, 'CALL01')
      : ({ 'query' => { $name => 'CALL01' } }, { 'path' => "/probe?$name=CALL01" });
    for my $j (0 .. $#calls) {
      my $given = { %$options, %{ $clients[$j % @clients] } };
      my $call = Voxgig::Struct::clone($calls[$j]);
      my $which = 'call: ' . shown($call, $given);
      my ($client, $wire) = directly($given, $call);
      $sent++ if is(carried($wire, $scheme), 'CALL01', "$which goes out")
        && is_deeply($call, $calls[$j], "$which is not changed") && (0 == $i || registered($client, 'CALL01'));
      # Through a binary handle, what the entity's match holds is the call's own.
      my $yields = 'query' eq $where && 2 == $i;
      (undef, $wire) = answer_401($given, $scheme, undef, { $name => 'HELD01' });
      is(carried($wire, $scheme), $yields ? 'KEYED01' : 'HELD01', "$which: what a handle's entity holds");
      ($client, $wire) = answer_401($given, $scheme, { $name => 'CALL01' });
      if ($yields) {
        is(carried($wire, $scheme), 'KEYED01', "$which: an argument gives way");
        like(cleaned($client, 'CALL01'), qr/CALL01/, "$which: what gave way is no value to clean");
        next;
      }
      $sent++ if is(carried($wire, $scheme), 'CALL01', "$which: an argument goes out");
    }
  }
  note("call: what a call passed went out $sent time(s)");
}


# In a set of several, what the caller sets stands in for the one scheme it names
# and goes out beside the credentials of the others. Under the first set's
# name it gives way to another set, and goes out where that one sends nothing.
SKIP: {
  my %placing = map { ($_ => 1) } qw(apikey bearer basic);
  my @raw = grep { !@{ listed($_, 'credential') // [] } && !grep { !$placing{ $_->{kind} // '' } } schemes_of($_) } @SETS;
  my @several = grep { my $set = $_; 1 < scheme_count($set) && grep { defined } unshared($set) } @raw;
  my @first = placers($FIRST);
  my $named = sub { my ($scheme) = @_; return scalar grep { alike($scheme, $_) } @first };
  my @others = !@first ? () : grep { $_ != $FIRST && !grep { $named->($_) } schemes_of($_) } @raw;
  skip 'sets: no set of this SDK leaves a name for the caller to set', 1 unless @several || @others;
  my $why = resolved();
  skip $why, 1 if defined $why;
  my $send = sub {
    my ($set, $way, $keys, $scheme) = @_;
    my (undef, $wire, $said) = answer_401({ %$keys, 'auth' => { 'scheme' => $set->{name} }, %$way }, $scheme);
    return ($wire, $said, "sets: '$set->{name}' with " . shown($way));
  };
  my ($beside, $dropped, $kept) = (0, 0, 0);
  for my $set (@several) {
    for my $scheme (unshared($set)) {
      my @rest = grep { $_ != $scheme } schemes_of($set);
      my $keys = { map { %{ ProjectNameTestRunner::credential('SETKEY01', undef, $_) } } @rest };
      for my $way (ways($scheme, 'CALLER01')) {
        my ($wire, $said, $which) = $send->($set, $way, $keys, $scheme);
        my $passed = is(carried($wire, $scheme), 'CALLER01', "$which goes out");
        for my $other (@rest) {
          $passed = like(carried($wire, $other) // '', qr/\A(?:(?!, ).)+\z/, "$which beside $other->{name}") && $passed;
        }
        $passed = is($said, 'request: 401: Unauthorized', "$which reads bare") && $passed;
        $beside++ if $passed;
      }
    }
  }
  for my $set (@others) {
    for my $scheme (@first) {
      for my $way (ways($scheme, 'CALLER01')) {
        my ($wire, undef, $which) = $send->($set, $way, keys_of($set), $scheme);
        is(carried($wire, $scheme), undef, "$which gives way") and $dropped++;
        ($wire) = $send->($set, $way, {}, $scheme);
        is(carried($wire, $scheme), 'CALLER01', "$which goes out where the set sends nothing") and $kept++;
      }
    }
  }
  note("sets: the caller's credential went out beside $beside credential(s), gave way to $dropped other set(s), "
    . "and went out for $kept that sent none");
}


# A set whose scheme needs a feature that is off, the signer or the secrets
# feature that refreshes a token the caller does not hold, constructs where the
# project does not require its credential, and a 401 to it names the feature.
# What the caller sets under the scheme's name goes out in its place.
SKIP: {
  my @needing = grep { my $set = $_; '' ne ($set->{name} // '') && grep { defined $_->{feature} } schemes_of($set) }
    @SETS;
  skip 'features: no set of this SDK needs a feature', 1 unless @needing;
  my ($named, $refused, $stood) = (0, 0, 0);
  for my $set (@needing) {
    my $signs = signing(schemes_of($set));
    my $keys = $signs ? holding([map { id_path($_) } ProjectNameTestRunner::set_ids($set)], 'v1') : {};
    my $off = {};
    for my $scheme (grep { defined $_->{feature} && has_feature($_->{feature}) } schemes_of($set)) {
      ProjectNameTestRunner::place($off, ProjectNameTestRunner::path_of("feature.$scheme->{feature}.active"),
        Voxgig::Struct::JFALSE());
    }
    my $options = { %$keys, %$off, 'auth' => { 'scheme' => $set->{name} } };
    if (@{ listed($set, 'credential') // [] }) {
      refused_by($options, $signs ? 'hmac_inactive' : 'auth_required', "features: '$set->{name}' with its feature off");
      $refused++;
      next;
    }
    my (undef, undef, $said) = answer_401($options);
    for my $scheme (grep { defined $_->{feature} } schemes_of($set)) {
      like($said, qr/\Qthe $scheme->{feature} feature is not active\E/,
        "features: a 401 to '$set->{name}' names the $scheme->{feature} feature");
    }
    $named++;
    my ($one) = schemes_of($set);
    my $header = Voxgig::Struct::ismap($one->{hmac}) ? $one->{hmac}{header} // '' : '';
    next if 1 < scheme_count($set) || ($signs && '' eq $header);
    my $scheme = $signs ? scheme_at('header', $header) : $one;
    for my $way (ways($scheme, 'CALLER01')) {
      my (undef, $wire, $bare) = answer_401({ %$options, %$way }, $scheme);
      my $which = 'features: ' . shown($way);
      is($bare, 'request: 401: Unauthorized', "$which: a 401 reads bare");
      is(carried($wire, $scheme), 'CALLER01', "$which goes out") and $stood++;
    }
  }
  note("features: $named set(s) constructed with a feature off and a 401 named it, $refused refused, "
    . "the caller's credential sent for one on $stood request(s)");
}

done_testing();
