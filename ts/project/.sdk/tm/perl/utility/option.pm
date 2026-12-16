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
  return sub { allow_set(defined $OPTION{$id} ? walk($_[0], $OPTION{$id}{path}) : undef) };
}

our %DERIVED = (
  'featureorder' => { 'slot' => $SIZE },
  'testmode' => { 'slot' => $SIZE + 1 },
  'scheme' => { 'slot' => $SIZE + 2 },
  'allowmethod' => { 'slot' => $SIZE + 3, 'derive' => derive_allow('allow.method') },
  'allowop' => { 'slot' => $SIZE + 4, 'derive' => derive_allow('allow.op') },
);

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
sub untabled {
  my ($ctx, $entry) = @_;
  my $client = hashed($ctx) ? $ctx->{client} : undef;
  my $options = hashed($ctx) ? $ctx->{options} : undef;
  my $rootctx = hashed($client) ? $client->{_rootctx} : undef;
  if (!defined $options && hashed($rootctx) && Voxgig::Struct::islist($rootctx->{optable})) {
    return $rootctx->{optable}[ $entry->{slot} ];
  }
  $options = $client->options_map
    if !defined $options && Scalar::Util::blessed($client) && $client->can('options_map');
  return $entry->{derive}->($options) if ref $entry->{derive} eq 'CODE';
  if (exists $entry->{active} && !$entry->{active}) {
    return Voxgig::Struct::is_jnull($entry->{default}) ? undef : $entry->{default};
  }
  return defined $entry->{path} ? walk($options, $entry->{path}) : undef;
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
  return ProjectNameHelpers::is_true(feature_option($ctx, 'secrets', 'active'));
}

# A feature's options in the shape its own model declares, wherever a project sets them.
# (ProjectNameContext $ctx, Str $name) -> HashRef
sub feature_options {
  my ($ctx, $name) = @_;
  my $fmap = option($ctx, $OPTION{feature});
  my $given = Voxgig::Struct::ismap($fmap) ? $fmap->{$name} : undef;
  my %out = Voxgig::Struct::ismap($given) ? %$given : ();
  my $own = $FEATURE{$name};
  if (defined $own) {
    my $prefix = $OPTION{feature}{path} . ".$name.";
    # Every moved key goes before any is restored, since options may swap paths.
    for my $key (keys %$own) {
      my $path = $own->{$key}{path};
      if (0 == index($path, $prefix) && $path ne $prefix . $key) {
        delete $out{ (split /\./, substr($path, length $prefix))[0] };
      }
    }
    for my $key (keys %$own) {
      my $val = option($ctx, $own->{$key});
      $out{$key} = $val if defined $val;
    }
  }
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
  push @table, @{$derived}{qw(featureorder testmode scheme allowmethod allowop)};
  return \@table;
}

# Where a caller set a moved or retired option: the first, by id.
# (HashRef $opts) -> (HashRef $entry, Str $at, Bool $moved) | ()
sub refused_option {
  my ($opts) = @_;
  for my $entry (@ENTRIES) {
    for my $at (@{ $entry->{was} || [] }) {
      return ($entry, $at, 1) if present($opts, $at);
    }
    return ($entry, $entry->{path}, 0)
      if defined $entry->{retired} && present($opts, $entry->{path});
  }
  return ();
}

# The names a comma-separated allow option lists, upper-cased.
# (Any $list) -> HashRef
sub allow_set {
  my ($list) = @_;
  return {} unless defined $list && !ref $list;
  my %set;
  for my $name (split /,/, $list) {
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
