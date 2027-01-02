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
  qw(base path server apikey token username password key prefix suffix secret);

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
my ($OPTION, @TO_PATH, @TO_HOME, @ASKED, @RETIRED);

sub option_table {
  return $OPTION if defined $OPTION;
  require(Cwd::abs_path("$DIR/../schema.pm"));
  $OPTION = ProjectNameSchema::option();
  my @moved = grep { defined $_->{home} } map { $OPTION->{$_} } sort keys %$OPTION;
  @TO_PATH = deepest(map { [$_->{home}, $_->{path}] } @moved);
  @TO_HOME = deepest(map { [$_->{path}, $_->{home}] } @moved);
  # Those the model requires, each with the value a test that leaves it out gives.
  @ASKED = grep { defined $OPTION->{$_}{example} } sort keys %$OPTION;
  @RETIRED = map { $_->{path} } grep { defined $_->{retired} } map { $OPTION->{$_} } sort keys %$OPTION;
  return $OPTION;
}

sub deepest {
  my @moves = @_;
  my @depth = map { $_->[0] =~ tr/.// } @moves;
  return @moves[ sort { $depth[$b] <=> $depth[$a] || $a <=> $b } 0 .. $#moves ];
}

# Options a test writes at the generator's paths, at this SDK's model paths,
# with each one this SDK requires that the test leaves out.
sub at_path { return filled(cleared(as_given($_[0]))) }

# The same with nothing added: for a test whose subject is an option left out.
sub as_given { option_table(); return moved($_[0], \@TO_PATH) }

# Options less each retired one they only clear, which this SDK refuses in any form.
sub cleared {
  my ($opts) = @_;
  return $opts unless @RETIRED;
  return changed($opts, sub {
    my ($out) = @_;
    for my $path (@RETIRED) {
      my $val = walk($out, $path);
      take($out, [split /\./, $path]) if defined $val && !$val;
    }
  });
}

# Options this SDK hands back, where the generator sets them.
sub at_home { option_table(); return moved($_[0], \@TO_HOME) }

# The option ids the first set binds, a key or user slot before a secret.
my @SLOTS = qw(key token user id pass secret);
my (@BOUND, @ENTRIES, %BYNAME, @NAMES, @QUOTED, %BYKEY);

# Each option by its id, and each active one by each path it was set at (D36).
# An earlier path several options list names the one the first scheme binds,
# else the first.
sub option_index {
  return if @ENTRIES;
  my $option = option_table();
  require(Cwd::abs_path("$DIR/../config.pm")) unless ProjectNameConfig->can('make_config');
  my $config = ProjectNameConfig::shared_config();
  my ($sets, $schemes) = ($config->{sets}, $config->{schemes});
  @BOUND = 'ARRAY' eq ref $sets && 'HASH' eq ref $sets->[0] ? set_ids($sets->[0])
    : slot_ids('ARRAY' eq ref $schemes ? $schemes->[0] : undef);
  @ENTRIES = map { +{ %{ $option->{$_} }, 'id' => $_ } } sort keys %$option;
  %BYNAME = map { ($_->{id} => $_) } @ENTRIES;
  my %bound = map { ($_ => 1) } @BOUND;
  my $claims = sub { $bound{ $_[0]{id} } ? 0 : 1 };
  for my $entry (sort { $claims->($a) <=> $claims->($b) || $a->{slot} <=> $b->{slot} } @ENTRIES) {
    for my $was (@{ $entry->{active} ? $entry->{was} || [] : [] }) {
      $BYNAME{$was} = $entry unless defined $BYNAME{$was} && $BYNAME{$was}{active};
    }
  }
  @NAMES = sort keys %BYNAME;
  # The earlier names a message can quote: camel-cased or dotted, never a word.
  @QUOTED = sort { length($b) <=> length($a) || $a cmp $b }
    grep { $_ ne $BYNAME{$_}{id} && /[A-Z.]/ } @NAMES;
  # A feature's option by the key its source reads, where no id or earlier
  # path names it.
  for my $entry (grep { $_->{active} && defined $_->{feature} } @ENTRIES) {
    my $key = "feature.$entry->{feature}.$entry->{key}";
    $BYKEY{$key} = $entry->{id} unless defined $BYNAME{$key};
  }
  return;
}

# Where this SDK sets an option a test names by its id or by a path it was
# set at. A name no option has, beneath one that has, follows it.
sub path_of {
  my ($name) = @_;
  option_index();
  my ($head) = sort { length($b) <=> length($a) } grep { $name eq $_ || 0 == index($name, "$_.") } @NAMES;
  return defined $head ? $BYNAME{$head}{path} . substr($name, length $head) : renamed($name, \@TO_PATH);
}

sub home_of { option_table(); return renamed($_[0], \@TO_HOME) }

# Where this SDK sets the options the first set binds, a key or user first.
sub bound {
  option_index();
  return map { path_of($_) } @BOUND;
}

# The options that give a scheme, the first set's by default, a credential:
# its first slot takes `value`, its second `second`.
sub credential {
  my ($value, $second, $scheme) = @_;
  option_index();
  my @ids = defined $scheme ? slot_ids($scheme) : @BOUND;
  my $opts = {};
  for my $i (0 .. $#ids) {
    my $val = 0 == $i ? $value : 1 == $i ? $second : undef;
    place($opts, setting_path($ids[$i]), $val) if defined $val;
  }
  return $opts;
}

sub setting_path {
  my ($id) = @_;
  my $entry = option_table()->{$id};
  return 'HASH' eq ref $entry ? $entry->{home} // $entry->{path} // $id : $id;
}

# A value at a dotted path, merged with a map already there unless it replaces it.
sub place {
  my ($node, $path, $value, $replace) = @_;
  my @keys = split /\./, $path;
  my $last = pop @keys;
  for my $key (@keys) {
    $node->{$key} = {} unless 'HASH' eq ref $node->{$key};
    $node = $node->{$key};
  }
  my $here = $node->{$last};
  $node->{$last} = !$replace && 'HASH' eq ref $here && 'HASH' eq ref $value ? { %$here, %$value } : $value;
  return;
}

# A value's kind as the option table's former forms name it: perl's undef is
# null, and a corpus boolean is JSON::PP's.
sub kind_of {
  my ($val) = @_;
  return 'null' if !defined $val || Voxgig::Struct::is_jnull($val);
  return 'boolean' if Scalar::Util::blessed($val) && $val->isa('JSON::PP::Boolean');
  my $type = Voxgig::Struct::typify($val);
  return 'list' if $type & Voxgig::Struct::T_list();
  return 'map' if $type & Voxgig::Struct::T_map();
  return 'boolean' if $type & Voxgig::Struct::T_boolean();
  return 'number' if $type & Voxgig::Struct::T_number();
  return 'string' if $type & Voxgig::Struct::T_string();
  return 'other';
}

# A value a corpus case gives in an earlier form, given to `into` in today's:
# true where it was one. A map replaced a scalar where it holds keys no option
# has; a number sets each leaf of the map that replaced it; a string sets a
# list of its comma-separated parts, or a number; null switches it off.
sub former {
  my ($name, $value, $into) = @_;
  option_index();
  my $kind = kind_of($value);
  my $map = 'map' ne $kind || grep {
    my $sub = "$name.$_";
    !grep { $sub eq $_ || 0 == index($_, "$sub.") } @NAMES;
  } keys %$value;
  my $path = path_of($name);
  my ($entry) = grep {
    my $earlier = $_->{earlier};
    'HASH' eq ref $earlier && defined $earlier->{at} && ($name eq $earlier->{at} || $path eq $earlier->{at})
      && $kind eq ($earlier->{from} // '') && $map
  } @ENTRIES;
  return 0 unless defined $entry;
  if ('option_moved' eq $entry->{earlier}{code}) {
    $into->($entry->{id}, $value);
  }
  elsif ('null' eq $kind) {
    $into->("$name.active", Voxgig::Struct::JFALSE());
  }
  elsif ($entry->{id} ne $name) {
    $into->($_->{id}, $value) for grep { $_->{active} && 0 == index($_->{id}, "$name.") } @ENTRIES;
  }
  else {
    $into->($entry->{id}, 'ARRAY' eq ref $entry->{default}
      ? [ grep { '' ne $_ } map { s/^\s+|\s+$//gr } split /,/, "$value" ] : 0 + $value);
  }
  return 1;
}

# The options a corpus case writes (D36), where this SDK sets them: each named
# by its id or a path it was set at, in today's form; one this SDK does not
# take, a retired one among them, is left out. A feature's options in the
# array form of `feature` stay in its entry.
sub translated {
  my ($opts) = @_;
  option_index();
  $opts = {} unless 'HASH' eq ref $opts;
  my $out = {};
  my $visit;
  $visit = sub {
    my ($node, $prefix, $into) = @_;
    for my $key (sort keys %$node) {
      my $name = '' eq $prefix ? $key : "$prefix.$key";
      my $value = $node->{$key};
      next if former($name, $value, $into);
      if ('HASH' eq ref $value && %$value && grep { 0 == index($_, "$name.") } @NAMES) {
        $visit->($value, $name, $into);
      }
      elsif (!defined $BYNAME{$name} || !defined $BYNAME{$name}{active} || $BYNAME{$name}{active}) {
        $into->($name, $value);
      }
    }
  };
  my $at = sub { path_of($BYKEY{ $_[0] } // $_[0]) };
  my $feature = 'ARRAY' eq ref $opts->{feature} ? $opts->{feature} : undef;
  my %rest = %$opts;
  delete $rest{feature} if defined $feature;
  $visit->(\%rest, '', sub { place($out, $at->($_[0]), $_[1]) });
  if (defined $feature) {
    my $block = path_of('feature') . '.';
    place($out, path_of('feature'), [ map {
      my $item = $_;
      if ('HASH' ne ref $item || !defined $item->{name} || ref $item->{name}) {
        $item;
      }
      else {
        my $entry = { 'name' => $item->{name} };
        my $own = $block . $item->{name} . '.';
        my %fopts = %$item;
        delete $fopts{name};
        $visit->(\%fopts, "feature.$item->{name}", sub {
          my ($key, $value) = @_;
          my $path = $at->($key);
          0 == index($path, $own) ? place($entry, substr($path, length $own), $value) : place($out, $path, $value);
        });
        $entry;
      }
    } @$feature ], 1);
  }
  return $out;
}

sub renamed {
  my ($path, $moves) = @_;
  my ($found) = sort { length($b->[0]) <=> length($a->[0]) }
    grep { $path eq $_->[0] || 0 == index($path, $_->[0] . '.') } @$moves;
  return defined $found ? $found->[1] . substr($path, length $found->[0]) : $path;
}

# Deepest first, each value leaves the maps it emptied and merges into a map
# already at its new path.
sub moved {
  my ($opts, $moves) = @_;
  return $opts unless @$moves;
  return changed($opts, sub {
    my ($out) = @_;
    for my $move (@$moves) {
      my ($found, $val) = take($out, [split /\./, $move->[0]]);
      put($out, [split /\./, $move->[1]], $val) if $found;
    }
  });
}

# Options at their paths, with the example of each required one a live client
# lacks but those at `@left`: a feature's only where they, or the model, turn
# the feature on, and for the scheme the set their own credential chooses.
sub filled {
  my ($opts, @left) = @_;
  option_table();
  return $opts unless @ASKED;
  my %left = map { $_ => 1 } grep { defined } @left;
  return changed($opts // {}, sub {
    my ($out) = @_;
    return if grep { ProjectNameHelpers::is_true(walk($out, path_of($_))) } 'test.active', 'feature.test.active';
    for my $id (@ASKED) {
      my $entry = $OPTION->{$id};
      next if $left{ $entry->{path} } || !vacant($out, $entry->{path});
      next unless !defined $entry->{feature} || turned_on($out, $entry->{feature});
      my $name = 'auth.scheme' eq $id ? (set_of($out) // {})->{name} // '' : '';
      put($out, [split /\./, $entry->{path}], copied('' eq $name ? $entry->{example} : $name));
    }
  });
}

# Whether a value put at a path would replace none.
sub vacant {
  my ($node, $path) = @_;
  for my $key (split /\./, $path) {
    return 0 unless 'HASH' eq ref $node;
    return 1 unless exists $node->{$key};
    $node = $node->{$key};
  }
  return 0;
}

# The options of a client that sets none, read once.
my $STARTED;

sub turned_on {
  my ($opts, $name) = @_;
  my $path = path_of("feature.$name.active");
  return ProjectNameHelpers::is_true(
    walk($opts, $path) // walk($STARTED //= ProjectNameSDK->test->options, $path));
}

# A copy of options, changed while a feature list is the map it names.
sub changed {
  my ($opts, $change) = @_;
  return $opts unless 'HASH' eq ref $opts;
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
  $change->($out);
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

# A message naming an option by an earlier name, naming it as this SDK sets it.
sub renamed_text {
  my ($text) = @_;
  option_index();
  for my $name (@QUOTED) {
    my $path = $BYNAME{$name}{path};
    $text =~ s/(?<![\w.\$])\Q$name\E(?![\w\$])/$path/g;
  }
  return $text;
}

sub walk {
  my ($node, $path) = @_;
  for my $key (split /\./, $path) {
    return undef unless 'HASH' eq ref $node;
    $node = $node->{$key};
  }
  return $node;
}

# The name of the set that options choose, by those options: a client says it.
my %CHOSEN;

# The set a client of these options (at their paths) uses, and the scheme of
# a set of one. A set is chosen by the values its schemes' slots hold too.
sub set_of {
  my ($opts) = @_;
  $opts = {} unless 'HASH' eq ref $opts;
  my $sets = ProjectNameConfig::shared_config()->{sets} // [];
  my %seen;
  my @ids = grep { defined $_ && !ref $_ && !$seen{$_}++ } ('auth.active', 'auth.scheme', 'server.name', 'base',
    map { values %{ 'HASH' eq ref $_->{slot} ? $_->{slot} : {} } }
    map { @{ 'ARRAY' eq ref $_->{scheme} ? $_->{scheme} : [] } } grep { 'HASH' eq ref $_ } @$sets);
  my $scope = {};
  for my $id (@ids) {
    my $val = walk($opts, path_of($id));
    place($scope, path_of($id), $val) if defined $val;
  }
  my $asked = Voxgig::Struct::jsonify($scope, { indent => 0 });
  $CHOSEN{$asked} = walk(ProjectNameSDK->test(undef, $scope)->options(), path_of('auth.scheme'))
    unless exists $CHOSEN{$asked};
  my $name = $CHOSEN{$asked};
  return undef unless defined $name;
  my ($set) = grep { 'HASH' eq ref $_ && ($_->{name} // '') eq $name } @$sets;
  return $set;
}

sub scheme_of {
  my $set = set_of($_[0]);
  my $schemes = defined $set && 'ARRAY' eq ref $set->{scheme} ? $set->{scheme} : [];
  return undef unless 1 == @$schemes;
  my ($scheme) = grep { 'HASH' eq ref $_ && ($_->{name} // '') eq ($schemes->[0]{name} // '') }
    @{ ProjectNameConfig::shared_config()->{schemes} // [] };
  return $scheme;
}

# Whether a client of these options would sign.
sub signs {
  my $set = set_of($_[0]);
  return (grep { 'hmac' eq ($_->{kind} // '') }
    @{ defined $set && 'ARRAY' eq ref $set->{scheme} ? $set->{scheme} : [] }) ? 1 : 0;
}

# The kinds of scheme that place a credential, and those that send it as given.
use constant PLACING => ['apikey', 'bearer', 'basic'];
use constant RAW => ['apikey', 'bearer'];

# A scheme's options by slot, the credential's slot first.
sub slot_ids {
  my ($scheme) = @_;
  my $slot = 'HASH' eq ref $scheme && 'HASH' eq ref $scheme->{slot} ? $scheme->{slot} : {};
  my %rank = map { ($SLOTS[$_] => $_) } 0 .. $#SLOTS;
  return map { $slot->{$_} } sort { ($rank{$a} // @SLOTS) <=> ($rank{$b} // @SLOTS) } keys %$slot;
}

# A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
sub set_ids {
  my ($set) = @_;
  my (@ids, %seen);
  for my $scheme (@{ 'HASH' eq ref $set && 'ARRAY' eq ref $set->{scheme} ? $set->{scheme} : [] }) {
    my $kind = $scheme->{kind} // '';
    my @each = 'client' eq $kind || 'refresh' eq $kind
      ? ('HASH' eq ref $scheme->{slot} ? $scheme->{slot}{token} : undef) : slot_ids($scheme);
    push @ids, grep { defined $_ && !ref $_ && !$seen{$_}++ } @each;
  }
  return @ids;
}

# A test of where the credential goes needs a scheme of one of `kinds`, sent
# alone. Options are kept where the client's scheme is of those kinds and no
# other scheme of them holds the values; else they are pinned to the first
# such scheme placing where the primary does, each value moved by position
# from the scheme holding it; undef where there is none.
sub keyed {
  my ($opts, $kinds) = @_;
  $opts = {} unless 'HASH' eq ref $opts;
  my %kind = map { ($_ => 1) } @{ $kinds // PLACING };
  my $config = ProjectNameConfig::shared_config();
  my $schemes = $config->{schemes} // [];
  my $set = set_of($opts);
  return $opts unless defined $set;
  my $chosen = scheme_of($opts);
  my $option = option_table();
  my @own = defined $chosen ? slot_ids($chosen) : set_ids($set);
  my $holds = sub {
    grep { defined $option->{$_} && defined walk($opts, $option->{$_}{path}) } @_;
  };
  my $given;
  if (!$holds->(@own)) {
    ($given) = grep { $kind{ $_->{kind} // '' } && $holds->(slot_ids($_)) }
      map { 'HASH' eq ref $_ && 'ARRAY' eq ref $_->{scheme} ? grep { 'HASH' eq ref $_ } @{ $_->{scheme} } : () }
      @{ $config->{sets} // [] };
  }
  return $opts if defined $chosen && $kind{ $chosen->{kind} // '' } && !defined $given;
  my %alone = map { ($_->{scheme}[0]{name} // '' => 1) }
    grep { 'HASH' eq ref $_ && 'ARRAY' eq ref $_->{scheme} && 1 == @{ $_->{scheme} } } @{ $config->{sets} // [] };
  my $where = sub {
    my ($scheme) = @_;
    ('HASH' eq ref $scheme && 'HASH' eq ref $scheme->{auth} ? $scheme->{auth}{in} : undef) // 'header';
  };
  my ($scheme) = grep {
    $alone{ $_->{name} // '' } && $kind{ $_->{kind} // '' } && $where->($_) eq $where->($schemes->[0])
  } @$schemes;
  return undef unless defined $scheme;
  my $out = copied($opts);
  my @to = slot_ids($scheme);
  my @values = map { [ take($out, [split /\./, $option->{$_}{path}]) ] }
    defined $given ? slot_ids($given) : @own;
  place($out, path_of('auth.scheme'), $scheme->{name});
  for my $i (0 .. $#values) {
    my ($found, $value) = @{ $values[$i] };
    place($out, $option->{ $to[$i] }{path}, $value) if $found && defined $to[$i];
  }
  return $out;
}

# Why a test of where the credential goes skips: no scheme places one alone where
# the client signs or sends several, or each encodes the key a raw case sends as given.
use constant UNKEYED => 'a client of these options signs or sends several credentials, and this SDK declares no scheme '
  . 'placing one alone where its primary does';

use constant UNRAW => 'this SDK declares no scheme sending a key as given where its primary '
  . 'places one';


# A client that would sign is refused while the signer is off, so where this
# SDK carries the signer these options switch it on, as a caller would.
sub signed {
  my ($opts) = @_;
  $opts = {} unless 'HASH' eq ref $opts;
  my $features = ProjectNameConfig::shared_config()->{feature};
  return $opts unless 'HASH' eq ref $features && defined $features->{hmac} && signs($opts);
  my %feature = ('HASH' eq ref $opts->{feature} ? %{ $opts->{feature} } : ());
  my %hmac = ('HASH' eq ref $feature{hmac} ? %{ $feature{hmac} } : (), 'active' => 1);
  return { %$opts, 'feature' => { %feature, 'hmac' => \%hmac } };
}

# Every endpoint of these operations, entity by entity.
sub endpoints {
  my (@opnames) = @_;
  my $entities = ProjectNameConfig::shared_config()->{entity} // {};
  my @out;
  for my $entity (sort keys %$entities) {
    for my $op (@opnames) {
      my $def = ($entities->{$entity}{op} // {})->{$op} // {};
      push @out, map { [$entity, $op, $_] } @{ $def->{points} // [] };
    }
  }
  return @out;
}

# What this SDK can be asked: its lists and loads, or its writes where it
# declares neither.
sub askable {
  my @reads = endpoints(qw(list load));
  return @reads ? @reads : endpoints(qw(remove update patch create));
}

# Why a test that calls an operation skips.
use constant UNCALLED => 'this SDK declares no operation to call';

my %SAMPLE = ('INTEGER' => 1, 'NUMBER' => 1, 'BOOLEAN' => Voxgig::Struct::JTRUE());

# What a call has to give an endpoint: each argument it requires, by its type,
# any other name that chooses the endpoint but one the client sends, and its
# action.
sub needed_args {
  my ($point) = @_;
  my $declared = $point->{args} // {};
  my $select = $point->{select} // {};
  my @routed = map { @{ $declared->{$_} // [] } } qw(query header cookie);
  my %routed = map { ($_->{name} => 1) } @routed;
  my %args = map { ($_ => 'x01') } grep { !$routed{$_} } @{ $select->{exist} // [] };
  for my $arg (grep { $_->{reqd} } @{ $declared->{params} // [] }, @routed) {
    $args{ $arg->{name} } = $SAMPLE{ ($arg->{type} // '') =~ s/[^A-Z]//gr } // 'x01';
  }
  $args{'$action'} = $select->{'$action'} if defined $select->{'$action'};
  return \%args;
}

# The client's accessor of each entity, by the entity's name.
sub accessors {
  my ($client) = @_;
  my %found;
  no strict 'refs';
  for my $sym (sort keys %{ ref($client) . '::' }) {
    next unless $sym =~ /^[A-Z]/ && defined &{ ref($client) . "::$sym" };
    my $ent = eval { $client->$sym() };
    next unless Scalar::Util::blessed($ent) && $ent->can('get_name');
    $found{ $ent->get_name // '' } = $sym;
  }
  return \%found;
}

# The calls of a client that can reach the API, each to be run with what its
# endpoint needs. An operation the config declares and no accessor answers is
# an error.
sub calls {
  my ($client) = @_;
  my $found = accessors($client);
  return map {
    my ($entity, $op, $point) = @$_;
    my $accessor = $found->{$entity};
    die "no accessor of this client answers $entity.$op\n"
      unless defined $accessor && $client->$accessor()->can($op);
    sub { return $client->$accessor()->$op(needed_args($point)) };
  } askable();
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
