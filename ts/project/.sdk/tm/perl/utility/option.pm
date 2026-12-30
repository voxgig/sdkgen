# ProjectName SDK utility: option

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../schema.pm"));

package ProjectNameOption;

our %OPTION = %{ ProjectNameSchema::option() };

# Each option in slot order, then what make_options derives, in the slots after.
my @ENTRIES = sort { $a->{slot} <=> $b->{slot} } values %OPTION;
my $SIZE = scalar @ENTRIES;

sub derive_allow {
  my ($id) = @_;
  return sub { allow_set(given_value($_[0], $OPTION{$id})) };
}

our %DERIVED = (
  'featureorder' => { 'slot' => $SIZE },
  'testmode' => { 'slot' => $SIZE + 1 },
  'set' => { 'slot' => $SIZE + 2 },
  'allowmethod' => { 'slot' => $SIZE + 3, 'derive' => derive_allow('allow.method') },
  'allowop' => { 'slot' => $SIZE + 4, 'derive' => derive_allow('allow.op') },
  # A base the caller gave wins over a point's servers; its variables fill theirs.
  'server' => { 'slot' => $SIZE + 5,
    'derive' => sub { +{ 'base' => 1, 'variable' => given_value($_[0], $OPTION{'server.variable'}) } } },
);

# The slot of a scheme's kind that carries its credential. Basic's password
# is its `pass` slot, and a signing key's secret its `secret` slot.
my %CREDENTIAL_SLOT = ('apikey' => 'key', 'bearer' => 'token', 'basic' => 'user', 'hmac' => 'id',
  'client' => 'token', 'refresh' => 'token');

# Each feature's options by the key its source reads.
my %FEATURE;
for my $entry (@ENTRIES) {
  $FEATURE{ $entry->{feature} }{ $entry->{key} } = $entry
    if defined $entry->{feature} && defined $entry->{key};
}

# The active options by the path a caller sets them at.
my %AT = map { ($_->{path} => $_) } grep { $_->{active} } @ENTRIES;

sub entries {
  return @ENTRIES;
}

# An option's value, from the table the client's context carries.
# (ProjectNameContext $ctx, HashRef|undef $entry) -> Any
sub option {
  my ($ctx, $entry) = @_;
  return undef unless defined $entry;
  my $table = hashed($ctx) ? $ctx->{optable} : undef;
  return Voxgig::Struct::islist($table) ? $table->[ $entry->{slot} ] : untabled($ctx, $entry);
}

# A context built by hand has no table: its options map is read as
# make_options would read it, else its client's table, else its client's options.
# A list of names, as a message shows it.
sub listed {
  my ($value) = @_;
  return '' unless Voxgig::Struct::islist($value);
  return join(',', map { defined $_ && !ref $_ ? $_ : '' } @$value);
}

sub untabled {
  my ($ctx, $entry) = @_;
  my $client = hashed($ctx) ? $ctx->{client} : undef;
  my $options = hashed($ctx) ? $ctx->{options} : undef;
  my $rootctx = hashed($client) ? $client->{_rootctx} : undef;
  if (!defined $options && hashed($rootctx) && Voxgig::Struct::islist($rootctx->{optable})) {
    return $rootctx->{optable}[ $entry->{slot} ];
  }
  $options = $client->options
    if !defined $options && Scalar::Util::blessed($client) && $client->can('options');
  return $entry->{derive}->($options) if ref $entry->{derive} eq 'CODE';
  if (exists $entry->{active} && !$entry->{active}) {
    return Voxgig::Struct::is_jnull($entry->{default}) ? undef : $entry->{default};
  }
  return given_value($options, $entry);
}

# The value at an option's path, else the default make_options fills there.
# Not `given`, a perl keyword under the switch feature.
sub given_value {
  my ($options, $entry) = @_;
  return undef unless defined $entry && defined $entry->{path};
  my $val = walk($options, $entry->{path});
  return $val if defined $val || !$entry->{active} || !defined $entry->{default};
  return Voxgig::Struct::clone($entry->{default});
}

sub config_option {
  my ($ctx, $entry) = @_;
  my $config = hashed($ctx) ? $ctx->{config} : undef;
  return walk(Voxgig::Struct::ismap($config) ? $config->{options} : undef, $entry->{path});
}

# The option a caller sets at a path, as the config's `needs` names it.
sub option_at {
  my ($ctx, $path) = @_;
  return option($ctx, defined $path ? $AT{$path} : undef);
}

# A feature's option by the key its source reads. The feature need not be in
# this SDK: one supplied by `extend` has only its place in the feature map.
sub feature_option {
  my ($ctx, $name, $key) = @_;
  my $entry = $FEATURE{$name} ? $FEATURE{$name}{$key} : undef;
  return option($ctx, $entry) if defined $entry;
  my $fmap = option($ctx, $OPTION{feature});
  my $block = Voxgig::Struct::ismap($fmap) ? $fmap->{$name} : undef;
  return Voxgig::Struct::ismap($block) ? $block->{$key} : undef;
}

sub feature_path {
  my ($name, $key) = @_;
  my $entry = $FEATURE{$name} ? $FEATURE{$name}{$key} : undef;
  return defined $entry ? $entry->{path} : $OPTION{feature}{path} . ".$name.$key";
}

# One predicate for the constructor's credential check and the mark a call carries.
sub secrets_active {
  my ($ctx) = @_;
  return ProjectNameHelpers::is_true(feature_option($ctx, 'secrets', 'active'))
    || ProjectNameHelpers::is_true(feature_option($ctx, 'station', 'active'));
}

# A feature's options by the keys its source reads, a dotted key as a map
# member, wherever the records place them.
# (ProjectNameContext $ctx, Str $name) -> HashRef
sub feature_options {
  my ($ctx, $name) = @_;
  my $fmap = option($ctx, $OPTION{feature});
  my $set = Voxgig::Struct::ismap($fmap) ? $fmap->{$name} : undef;
  my $out = Voxgig::Struct::ismap($set) ? { %$set } : {};
  my $own = $FEATURE{$name};
  if (defined $own) {
    my $prefix = $OPTION{feature}{path} . ".$name.";
    # Every path a key replaces goes before any key is placed: a key may be another's path.
    for my $key (sort keys %$own) {
      my $path = $own->{$key}{path};
      $out = without($out, [split /\./, substr($path, length $prefix)])
        if 0 == index($path, $prefix) && $path ne $prefix . $key;
    }
    for my $key (sort keys %$own) {
      my $val = option($ctx, $own->{$key});
      $out = within($out, [split /\./, $key], $val) if defined $val;
    }
  }
  return $out;
}

# A copy of a map without the value at a path, and without a map that held only it.
sub without {
  my ($map, $keys) = @_;
  my ($key, @rest) = @$keys;
  return $map unless Voxgig::Struct::ismap($map) && exists $map->{$key};
  my %out = %$map;
  my $inner = @rest ? without($map->{$key}, \@rest) : undef;
  if (!defined $inner || (Voxgig::Struct::ismap($inner) && !%$inner)) {
    delete $out{$key};
  }
  else {
    $out{$key} = $inner;
  }
  return \%out;
}

# A copy of a map with a value at a path, making the maps on the way.
sub within {
  my ($map, $keys, $val) = @_;
  my ($key, @rest) = @$keys;
  my %out = Voxgig::Struct::ismap($map) ? %$map : ();
  $out{$key} = @rest ? within($out{$key}, \@rest, $val) : $val;
  return \%out;
}

# Each option read once at its path, or its default where it is off, then the derived values.
# (HashRef $opts, HashRef $derived) -> ArrayRef
sub make_option_table {
  my ($opts, $derived) = @_;
  my @table = map {
    $_->{active} ? walk($opts, $_->{path})
      : Voxgig::Struct::is_jnull($_->{default}) ? undef : Voxgig::Struct::clone($_->{default})
  } @ENTRIES;
  push @table, @{$derived}{qw(featureorder testmode set allowmethod allowop server)};
  return \@table;
}

# The refusal for the deepest path a caller set in a former form or path, at
# all where retired, or as a credential no scheme reads, the first by id of
# paths as deep: its code, the path, and the words that follow it. A path an
# active option took over is refused as moved.
# (HashRef $opts) -> (Str $code, Str $at, Str $text) | ()
sub refused_option {
  my ($opts) = @_;
  my @refused;
  my $deeper = sub { !@refused || depth($refused[1]) < depth($_[0]) };
  for my $entry (@ENTRIES) {
    my $earlier = $entry->{earlier};
    @refused = ($earlier->{code}, $earlier->{at}, $earlier->{text})
      if Voxgig::Struct::ismap($earlier) && $deeper->($earlier->{at})
        && former($opts, $earlier->{at}, $earlier->{from});
    for my $at (@{ $entry->{active} ? $entry->{was} || [] : [] }) {
      @refused = ('option_moved', $at, 'has moved: set ' . moved_to($at) . ' instead')
        if $deeper->($at) && present($opts, $at);
    }
    @refused = ('option_retired', $entry->{path}, "is retired: $entry->{retired}")
      if defined $entry->{retired} && $deeper->($entry->{path}) && present($opts, $entry->{path});
    for my $at (defined $entry->{unused} ? ($entry->{path}, @{ $entry->{was} || [] }) : ()) {
      @refused = ('option_unused', $at, "is not used: $entry->{unused}")
        if $deeper->($at) && present($opts, $at) && '' eq moved_to($at);
    }
  }
  return @refused;
}

sub depth {
  my @parts = split /\./, $_[0], -1;
  return scalar @parts;
}

# A value of the kind an option's former form took. A map where the options
# now sit beneath the same path is the former form only with a key of its own.
sub former {
  my ($opts, $at, $from) = @_;
  return 0 unless present($opts, $at);
  my $val = walk($opts, $at);
  return 0 unless kind_of($val) eq $from;
  return 1 unless 'map' eq $from;
  my %keys = map { ((split /\./, substr($_->{path}, length($at) + 1))[0] => 1) }
    grep { $_->{active} && 0 == index($_->{path}, "$at.") } @ENTRIES;
  return (!%keys || grep { !$keys{$_} } keys %$val) ? 1 : 0;
}

# Where an option set at a former path is set now: each option that names it.
sub moved_to {
  my ($at) = @_;
  return join ' or ', sort map { $_->{path} }
    grep { my $entry = $_; $entry->{active} && grep { $at eq $_ } @{ $entry->{was} || [] } } @ENTRIES;
}

# A value's kind as the table's former forms name it: perl's undef is null.
sub kind_of {
  my ($val) = @_;
  return 'null' if !defined $val || Voxgig::Struct::is_jnull($val);
  my $type = Voxgig::Struct::typify($val);
  return 'list' if $type & Voxgig::Struct::T_list();
  return 'map' if $type & Voxgig::Struct::T_map();
  return 'boolean' if $type & Voxgig::Struct::T_boolean();
  return 'number' if $type & Voxgig::Struct::T_number();
  return 'string' if $type & Voxgig::Struct::T_string();
  return 'other';
}

sub is_map {
  my ($val) = @_;
  return ref $val eq 'HASH' ? 1 : 0;
}

# The set of schemes the client authenticates with: none where auth is off,
# the API's first for a context built by hand.
# (ProjectNameContext $ctx) -> HashRef|undef
sub auth_set {
  my ($ctx) = @_;
  return undef if ProjectNameHelpers::is_false(option($ctx, $OPTION{'auth.active'}));
  return declared_set($ctx);
}

# The client's set whether or not auth is off: the API's first where it is.
# (ProjectNameContext $ctx) -> HashRef|undef
sub declared_set {
  my ($ctx) = @_;
  my $set = option($ctx, $DERIVED{set});
  return $set if Voxgig::Struct::ismap($set);
  my $config = hashed($ctx) ? $ctx->{config} : undef;
  my $sets = Voxgig::Struct::ismap($config) ? $config->{sets} : undef;
  return Voxgig::Struct::islist($sets) && Voxgig::Struct::ismap($sets->[0]) ? $sets->[0] : undef;
}

# A credential's value: what the secrets feature resolved, else the option's.
# (ProjectNameContext $ctx, Str|undef $id) -> Any
sub held_option {
  my ($ctx, $id) = @_;
  return undef unless defined $id;
  my $client = hashed($ctx) ? $ctx->{client} : undef;
  my $secrets = hashed($client) ? $client->{_secrets} : undef;
  my $held = Scalar::Util::blessed($secrets) && $secrets->can('credential')
    ? $secrets->credential($id) : undef;
  return defined $held && !ref $held && '' ne $held ? $held : option($ctx, $OPTION{$id});
}

# Unused here, kept for a project's own code: the set's first scheme.
# (ProjectNameContext $ctx) -> HashRef|undef
sub auth_scheme {
  my ($ctx) = @_;
  return undef if ProjectNameHelpers::is_false(option($ctx, $OPTION{'auth.active'}));
  return declared_scheme($ctx);
}

# The declared set's first scheme whether or not auth is off.
# (ProjectNameContext $ctx) -> HashRef|undef
sub declared_scheme {
  my ($ctx) = @_;
  my $set = declared_set($ctx);
  my $first = Voxgig::Struct::ismap($set) && Voxgig::Struct::islist($set->{scheme})
    ? $set->{scheme}[0] : undef;
  return undef unless Voxgig::Struct::ismap($first);
  my $config = hashed($ctx) ? $ctx->{config} : undef;
  my $schemes = Voxgig::Struct::ismap($config) ? $config->{schemes} : undef;
  for my $scheme (Voxgig::Struct::islist($schemes) ? @$schemes : ()) {
    return $scheme if Voxgig::Struct::ismap($scheme) && ($scheme->{name} // '') eq ($first->{name} // '');
  }
  return $first;
}

# The id of the option a slot of a scheme reads; the credential's slot by default.
sub slot_id {
  my ($scheme, $slot) = @_;
  return undef unless Voxgig::Struct::ismap($scheme) && Voxgig::Struct::ismap($scheme->{slot});
  $slot //= $CREDENTIAL_SLOT{ $scheme->{kind} // '' };
  my $id = defined $slot ? $scheme->{slot}{$slot} : undef;
  return defined $id && !ref $id ? $id : undef;
}

sub slot_option {
  my ($ctx, $scheme, $slot) = @_;
  my $id = slot_id($scheme, $slot);
  return defined $id ? option($ctx, $OPTION{$id}) : undef;
}

# The names an allow option lists, upper-cased.
# (Any $list) -> HashRef
sub allow_set {
  my ($list) = @_;
  my %set;
  for my $name (Voxgig::Struct::islist($list) ? @$list : ()) {
    next unless defined $name && !ref $name;
    (my $trimmed = $name) =~ s/^\s+|\s+$//g;
    $set{ uc $trimmed } = 1 if '' ne $trimmed;
  }
  return \%set;
}

sub allows {
  my ($set, $item) = @_;
  return defined $item && !ref $item && Voxgig::Struct::ismap($set) && $set->{ uc $item } ? 1 : 0;
}

sub walk {
  my ($node, $path) = @_;
  for my $key (split /\./, $path) {
    return undef unless Voxgig::Struct::ismap($node);
    $node = $node->{$key};
  }
  return $node;
}

# Set at a path, even to undef.
sub present {
  my ($node, $path) = @_;
  for my $key (split /\./, $path) {
    return 0 unless Voxgig::Struct::ismap($node) && exists $node->{$key};
    $node = $node->{$key};
  }
  return 1;
}

sub hashed {
  my ($val) = @_;
  return ref $val && 'HASH' eq (Scalar::Util::reftype($val) // '') ? 1 : 0;
}

1;
