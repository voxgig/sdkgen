# ProjectName SDK test runner

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));

package ProjectNameTestRunner;

my $DIR = $__dir;

my %ENVLOCAL;
my $TEST_CONTROL;

sub load_env_local {
  my $env_file = "$DIR/../SDKREL/.env.local";
  return unless -e $env_file;

  open my $fh, '<', $env_file or return;
  while (my $line = <$fh>) {
    $line =~ s/^\s+|\s+$//g;
    next if '' eq $line || $line =~ /^#/;
    my ($key, $val) = split /=/, $line, 2;
    next unless defined $key && defined $val;
    $key =~ s/^\s+|\s+$//g;
    $val =~ s/^\s+|\s+$//g;
    $ENVLOCAL{$key} = $val;
  }
  close $fh;
  return;
}

sub getenv {
  my ($key) = @_;
  return exists $ENVLOCAL{$key} ? $ENVLOCAL{$key} : $ENV{$key};
}

sub env_override {
  my ($m) = @_;
  my $live = getenv('PROJECTENV_TEST_LIVE');
  my $override = getenv('PROJECTENV_TEST_OVERRIDE');

  if ((defined $live && 'TRUE' eq $live)
    || (defined $override && 'TRUE' eq $override)) {
    for my $key (keys %$m) {
      my $envval = getenv($key);
      if (defined $envval && '' ne $envval) {
        $envval =~ s/^\s+|\s+$//g;
        if ($envval =~ /^\{/) {
          my $parsed = eval { Voxgig::Struct::parse_json($envval) };
          if (defined $parsed) {
            $m->{$key} = $parsed;
            next;
          }
        }
        $m->{$key} = $envval;
      }
    }
  }

  my $explain = getenv('PROJECTENV_TEST_EXPLAIN');
  $m->{'PROJECTENV_TEST_EXPLAIN'} = $explain if defined $explain && '' ne $explain;

  return $m;
}

sub entity_list_to_data {
  my ($list) = @_;
  my $out = [];
  for my $item (@{ $list || [] }) {
    # An entity is a blessed hash, which ismap also accepts, so it is asked
    # for its data first.
    if (Scalar::Util::blessed($item) && $item->can('data_get')) {
      my $d = $item->data_get;
      push @$out, $d if Voxgig::Struct::ismap($d);
    }
    elsif (Voxgig::Struct::ismap($item)) {
      push @$out, $item;
    }
  }
  return $out;
}

# Load sdk-test-control.json from this test dir; cache. Returns the
# empty-skip default if the file is missing or invalid.
sub load_test_control {
  return $TEST_CONTROL if defined $TEST_CONTROL;
  my $ctrl_path = "$DIR/sdk-test-control.json";
  $TEST_CONTROL = eval {
    open my $fh, '<:raw', $ctrl_path or die "no control file";
    local $/;
    my $text = <$fh>;
    close $fh;
    Voxgig::Struct::parse_json($text);
  };
  if (!defined $TEST_CONTROL) {
    $TEST_CONTROL = {
      'version' => 1,
      'test' => { 'skip' => {
        'live' => { 'direct' => [], 'entityOp' => [] },
        'unit' => { 'direct' => [], 'entityOp' => [] },
      }},
    };
  }
  return $TEST_CONTROL;
}

# Check sdk-test-control.json for a skip entry. Returns (skip, reason).
sub is_control_skipped {
  my ($kind, $name, $mode) = @_;
  my $ctrl = load_test_control();
  my $skip = ProjectNameHelpers::gpath($ctrl, "test.skip.$mode") || {};
  my $items = $skip->{$kind} || [];
  for my $item (@{ Voxgig::Struct::islist($items) ? $items : [] }) {
    next unless Voxgig::Struct::ismap($item);
    if ('direct' eq $kind && defined $item->{test} && $item->{test} eq $name) {
      return (1, $item->{reason});
    }
    if ('entityOp' eq $kind) {
      my $key = ($item->{entity} // '') . '.' . ($item->{op} // '');
      return (1, $item->{reason}) if $key eq $name;
    }
  }
  return (0, undef);
}

# Extra SDK options every LIVE client is constructed with, read from
# sdk-test-control.json `test.client.options`.
#
# The generated live client knows two things: the base URL (from the spec)
# and the credential (from the environment). Everything else about how a
# particular API wants to be talked to - which features to switch on, and
# with what settings - is a property of THAT API, known to the project and
# to nothing in the toolchain.
#
# Merged UNDER the generated fields, so the suite's own base/apikey/server
# values win: this ADDS to the live client, it does not redirect it.
#
# Reserved fields are stripped HERE rather than at each merge site: the
# generated hash only names a field when the model calls for one, so a
# "base" in this block would face no competing value and would silently
# redirect the whole suite - credential included - to another host.
my %LIVE_RESERVED = map { $_ => 1 }
  qw(base prefix suffix server apikey secret);

sub live_client_options {
  my $ctrl = load_test_control();
  my $opts = ProjectNameHelpers::gpath($ctrl, 'test.client.options');
  return {} unless Voxgig::Struct::ismap($opts);
  my %out;
  for my $k (keys %$opts) {
    $out{$k} = $opts->{$k} unless $LIVE_RESERVED{$k};
  }
  return \%out;
}

# Per-test live pacing delay (ms); default 500.
sub live_delay_ms {
  my $ctrl = load_test_control();
  my $v = ProjectNameHelpers::gpath($ctrl, 'test.live.delayMs');
  return $v if defined $v && !ref $v && $v =~ /^[0-9]+$/;
  return 500;
}

# A live check that did not pass, as main.kit.test.live.strict decides:
# strict fails the test, lenient skips it with the same reason. The caller
# leaves its block after either.
sub live_miss {
  my ($strict, $name, $reason) = @_;
  if ($strict) {
    Test::More::fail("$name: $reason");
  }
  else {
    Test::More->builder->skip("$name: $reason");
  }
  return;
}

# An account holding no record for the test to read skips either way.
sub live_empty {
  my ($name, $reason) = @_;
  Test::More->builder->skip("$name: $reason");
  return;
}

# A live list response's records: the body, or the first list an envelope
# holds.
sub live_list {
  my ($data) = @_;
  return $data if ref $data eq 'ARRAY';
  if (ref $data eq 'HASH') {
    for my $k (sort keys %$data) {
      return $data->{$k} if ref $data->{$k} eq 'ARRAY';
    }
  }
  return undef;
}

# A live response for a message: the SDK's error, or else its status and
# content type, never its body.
sub live_describe {
  my ($result) = @_;
  return 'no response' unless ref $result eq 'HASH';
  return '' . $result->{err} if defined $result->{err};
  my $ctype;
  for my $k (keys %{ $result->{headers} || {} }) {
    $ctype = $result->{headers}{$k} if lc($k) eq 'content-type';
  }
  my $out = 'HTTP ' . ($result->{status} // 'none');
  if (defined $ctype) {
    my ($media) = split /;/, $ctype;
    $media =~ s/^\s+|\s+$//g;
    $out .= " $media";
  }
  return $out;
}

# The record a create-less flow reads live: the first its list returns, put
# where the flow reads the fixture's existing records, a record with no
# identity taking the fallback. False once the test is settled.
sub live_existing {
  my ($setup, $strict, $label, $name, $list, $field, $fallback) = @_;
  my $found = eval { $list->() };
  if (my $err = $@) {
    live_miss($strict, $label, "Live list discovery failed: $err");
    return 0;
  }
  if (ref $found ne 'ARRAY') {
    live_miss($strict, $label, 'Live list discovery returned no list');
    return 0;
  }
  if (!@$found) {
    live_empty($label, "The account has no $name record to load");
    return 0;
  }
  my $first = $found->[0];
  my $record = (Scalar::Util::blessed($first) && $first->can('data_get'))
    ? $first->data_get : $first;
  if (ref $record ne 'HASH' || !defined $record->{$field}) {
    if (!defined $fallback) {
      live_miss($strict, $label, "Live entity test blocked: the listed $name record has no $field, "
        . "and neither *_ENTID nor the load route's example gives one");
      return 0;
    }
    $record = { (ref $record eq 'HASH' ? %$record : ()), $field => $fallback };
  }
  $setup->{data}{existing}{$name} = { 'live01' => $record };
  return 1;
}

# Sleeps test.live.delayMs before a live request.
sub live_pace {
  my $ms = live_delay_ms();
  select(undef, undef, undef, $ms / 1000) if $ms > 0;
  return;
}

# In a lenient live run a step that dies skips, observing the live API.
sub live_observe {
  my ($err, $setup, $strict, $label) = @_;
  die $err if $strict || !$setup->{live};
  Test::More->builder->skip("$label: live run, main.kit.test.live.strict is false: $err");
  return;
}

# Each option the model sets elsewhere than the generator: from where, to where.
# Read on first use, so this file loads where no schema.pm is generated.
my ($OPTION, @TO_PATH, @TO_HOME);

sub option_table {
  return $OPTION if defined $OPTION;
  require(Cwd::abs_path("$DIR/../schema.pm"));
  $OPTION = ProjectNameSchema::option();
  my @moved = grep { defined $_->{home} } map { $OPTION->{$_} } sort keys %$OPTION;
  @TO_PATH = deepest(map { [$_->{home}, $_->{path}] } @moved);
  @TO_HOME = deepest(map { [$_->{path}, $_->{home}] } @moved);
  return $OPTION;
}

sub deepest {
  my @moves = @_;
  my @depth = map { $_->[0] =~ tr/.// } @moves;
  return @moves[ sort { $depth[$b] <=> $depth[$a] || $a <=> $b } 0 .. $#moves ];
}

# Options a test writes at the generator's paths, at this SDK's model paths.
sub at_path { option_table(); return moved($_[0], \@TO_PATH) }

# Options this SDK hands back, where the generator sets them.
sub at_home { option_table(); return moved($_[0], \@TO_HOME) }

# Where this SDK's model sets what the generator sets at a path.
sub path_of { option_table(); return renamed($_[0], \@TO_PATH) }

sub home_of { option_table(); return renamed($_[0], \@TO_HOME) }

sub renamed {
  my ($path, $moves) = @_;
  my ($found) = sort { length($b->[0]) <=> length($a->[0]) }
    grep { $path eq $_->[0] || 0 == index($path, $_->[0] . '.') } @$moves;
  return defined $found ? $found->[1] . substr($path, length $found->[0]) : $path;
}

# Deepest first, each value leaves the maps it emptied and merges into a map
# already at its new path. A feature list is moved as the map it names.
sub moved {
  my ($opts, $moves) = @_;
  return $opts unless @$moves && 'HASH' eq ref $opts;
  my $out = copied($opts);
  my $named = sub { 'HASH' eq ref $_[0] && defined $_[0]{name} && !ref $_[0]{name} };
  my $flist = 'ARRAY' eq ref $out->{feature} ? $out->{feature} : undef;
  if (defined $flist) {
    $out->{feature} = { map {
      my %item = %{ copied($_) };
      delete $item{name};
      ($_->{name} => \%item);
    } grep { $named->($_) } @$flist };
  }
  for my $move (@$moves) {
    my ($found, $val) = take($out, [split /\./, $move->[0]]);
    put($out, [split /\./, $move->[1]], $val) if $found;
  }
  if (defined $flist) {
    my $fmap = 'HASH' eq ref $out->{feature} ? $out->{feature} : {};
    my $held = sub { 'HASH' eq ref $fmap->{$_[0]} ? %{ $fmap->{$_[0]} } : () };
    my %listed = map { $named->($_) ? ($_->{name} => 1) : () } @$flist;
    $out->{feature} = [
      (map { $named->($_) ? +{ 'name' => $_->{name}, $held->($_->{name}) } : $_ } @$flist),
      (map { +{ 'name' => $_, $held->($_) } } grep { !$listed{$_} } sort keys %$fmap),
    ];
  }
  return $out;
}

sub copied {
  my ($val) = @_;
  return 'HASH' eq ref $val ? { map { ($_ => copied($val->{$_})) } keys %$val } : $val;
}

# Whether the value was there, even as undef, and the value.
sub take {
  my ($node, $keys) = @_;
  my @chain = ($node);
  for my $key (@$keys[0 .. $#$keys - 1]) {
    $node = $node->{$key};
    return (0) unless 'HASH' eq ref $node;
    push @chain, $node;
  }
  return (0) unless exists $node->{ $keys->[-1] };
  my $val = delete $node->{ $keys->[-1] };
  for (my $i = $#chain; 0 < $i && !%{ $chain[$i] }; $i--) {
    delete $chain[$i - 1]{ $keys->[$i - 1] };
  }
  return (1, $val);
}

sub put {
  my ($node, $keys, $val) = @_;
  for my $key (@$keys[0 .. $#$keys - 1]) {
    $node->{$key} = {} unless 'HASH' eq ref $node->{$key};
    $node = $node->{$key};
  }
  my $last = $keys->[-1];
  $node->{$last} = 'HASH' eq ref $node->{$last} && 'HASH' eq ref $val
    ? { %$val, %{ $node->{$last} } } : $val;
  return;
}

# A client with features of a test's own, given as `extend`. Where this SDK
# retires that option, each active one joins the client after construction,
# at the end of its features, as the constructor would have added it.
sub extended_client {
  my ($opts) = @_;
  my $placed = at_path($opts);
  my $extend = 'HASH' eq ref $placed ? $placed->{extend} : undef;
  my $entry = option_table()->{extend};
  return ProjectNameSDK->new($placed)
    unless 'HASH' eq ref $entry && defined $entry->{retired} && 'ARRAY' eq ref $extend;
  my %rest = %$placed;
  delete $rest{extend};
  my $client = ProjectNameSDK->new(\%rest);
  for my $f (@$extend) {
    my $active = Scalar::Util::blessed($f) && $f->can('get_active') ? $f->get_active
      : 'HASH' eq ref $f ? $f->{active} : undef;
    $client->{_utility}{feature_add}->($client->{_rootctx}, $f)
      if ProjectNameHelpers::is_true($active);
  }
  return $client;
}

# Whether a client of these options would sign: its scheme is one the hmac
# feature signs with.
sub signs {
  my ($opts) = @_;
  $opts = {} unless 'HASH' eq ref $opts;
  my %scope = map { exists $opts->{$_} ? ($_ => $opts->{$_}) : () } qw(auth server base);
  my $held = at_home(ProjectNameSDK->test(undef, at_path(\%scope))->options_map());
  my $name = 'HASH' eq ref $held->{auth} ? $held->{auth}{scheme} : undef;
  return 0 unless defined $name;
  my ($scheme) = grep { 'HASH' eq ref $_ && ($_->{name} // '') eq $name }
    @{ ProjectNameConfig::shared_config()->{schemes} // [] };
  return 'hmac' eq ((defined $scheme ? $scheme->{kind} : undef) // '');
}

# A test of where the credential goes needs a scheme that places one. Where a
# client of these options would sign, they are pinned to the first declared
# scheme placing a key where the primary does; undef where there is none.
use constant UNKEYED => 'a client of these options signs, and this SDK declares no scheme '
  . 'placing a credential where its primary does';

sub keyed {
  my ($opts) = @_;
  $opts = {} unless 'HASH' eq ref $opts;
  return $opts unless signs($opts);

  my $config = ProjectNameConfig::make_config();
  my $where = sub { my ($auth) = @_; ('HASH' eq ref $auth ? $auth->{in} : undef) // 'header' };
  my $primary = $where->(at_home($config->{options} // {})->{auth});
  for my $scheme (@{ $config->{schemes} // [] }) {
    next if 'hmac' eq ($scheme->{kind} // '') || $primary ne $where->($scheme->{auth});
    my %auth = ('HASH' eq ref $opts->{auth} ? %{ $opts->{auth} } : (), 'scheme' => $scheme->{name});
    return { %$opts, 'auth' => \%auth };
  }
  return undef;
}

# A client that would sign is refused while the signer is off, so where this
# SDK carries the signer these options switch it on, as a caller would.
sub signed {
  my ($opts) = @_;
  $opts = {} unless 'HASH' eq ref $opts;
  my $features = ProjectNameConfig::make_config()->{feature};
  return $opts unless 'HASH' eq ref $features && defined $features->{hmac} && signs($opts);
  my %feature = ('HASH' eq ref $opts->{feature} ? %{ $opts->{feature} } : ());
  my %hmac = ('HASH' eq ref $feature{hmac} ? %{ $feature{hmac} } : (), 'active' => 1);
  return { %$opts, 'feature' => { %feature, 'hmac' => \%hmac } };
}

# The content a file flow moves, by the rule apidef writes its steps with:
# bytes as a byte string, text as characters.
sub file_content {
  my ($content, $size, $seed) = @_;
  my $n = 'text' eq $content ? 96 : 256;
  my @k = map { ($seed + 7 * int($_ / 2)) % $n } 0 .. $size - 1;
  return 'text' eq $content ? join('', map { 95 == $_ ? "\n" : chr(32 + $_) } @k) : pack('C*', @k);
}

1;
