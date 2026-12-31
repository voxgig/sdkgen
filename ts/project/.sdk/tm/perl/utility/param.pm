# ProjectName SDK utility: param

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/option.pm"));
require(Cwd::abs_path("$__dir/plain.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# A ParamDef is one entry of a point's args.params, a hash ref:
#   { name => Str, orig => Str, type => Str, kind => Str, reqd => Bool,
#     example => Any (optional) }
# (ProjectNameContext $ctx, ParamDef $paramdef) -> Any
$REGISTRY{param} = sub {
  my ($ctx, $paramdef) = @_;

  my $key = $paramdef->{name};

  my $akey = _param_alias($ctx->{point}, $key);
  if ($ctx->{spec} && '' ne $akey &&
    !defined ProjectNameHelpers::gp($ctx->{reqmatch}, $key) &&
    !defined ProjectNameHelpers::gp($ctx->{match}, $key)) {
    $ctx->{spec}{alias}{$akey} = $key;
  }

  return param_value($ctx, $ctx->{point}, $key);
};

# The name a point gives a parameter in the call, if it renames it.
sub _param_alias {
  my ($point, $key) = @_;
  return '' unless $point;
  my $alias_map = ProjectNameHelpers::to_map(ProjectNameHelpers::gp($point, 'alias'));
  my $ak = $alias_map ? ProjectNameHelpers::gp($alias_map, $key) : undef;
  return (defined $ak && !ref $ak) ? $ak : '';
}

# The name a call gives an argument: the model's, unless only the other is given.
# (ProjectNameContext $ctx, Str $name, Str $other) -> Str
sub given_name {
  my ($ctx, $name, $other) = @_;
  my $gives = sub {
    my ($key) = @_;
    return scalar grep { ProjectNameHelpers::given(ProjectNameHelpers::gp($_, $key)) }
      @$ctx{qw(reqmatch reqdata match data)};
  };
  return '' eq $other || $gives->($name) || !$gives->($other) ? $name : $other;
}

# The value the call or its entity gives a point's parameter, under its name
# or the point's alias for it, else the client's default for a declared one.
# (ProjectNameContext $ctx, HashRef|undef $point, Str $key) -> Any
sub param_value {
  my ($ctx, $point, $key) = @_;
  my $akey = _param_alias($point, $key);

  my $val = ProjectNameHelpers::gp($ctx->{reqmatch}, $key);
  $val = ProjectNameHelpers::gp($ctx->{match}, $key) if !defined $val;
  $val = ProjectNameHelpers::gp($ctx->{reqmatch}, $akey) if !defined $val && '' ne $akey;
  $val = ProjectNameHelpers::gp($ctx->{reqdata}, $key) if !defined $val;
  $val = ProjectNameHelpers::gp($ctx->{data}, $key) if !defined $val;

  if (!defined $val && '' ne $akey) {
    $val = ProjectNameHelpers::gp($ctx->{reqdata}, $akey);
    $val = ProjectNameHelpers::gp($ctx->{data}, $akey) if !defined $val;
  }

  if (!defined $val && $point) {
    my $pl = ProjectNameHelpers::gpath($point, 'args.params');
    for my $pd (Voxgig::Struct::islist($pl) ? @$pl : ()) {
      my $name = ProjectNameHelpers::gp($pd, 'name');
      next unless defined $name && !ref $name && $name eq $key;
      $val = param_default($ctx, $key, ProjectNameHelpers::gp($pd, 'orig'));
      last;
    }
  }

  return plain($val);
}

# The client's params option for a parameter, under the model's name for it,
# else the API's.
# (ProjectNameContext $ctx, Str $name, Str|undef $orig) -> Any
sub param_default {
  my ($ctx, $name, $orig) = @_;
  my $params = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{params});

  my $val = ProjectNameHelpers::gp($params, $name);
  $val = ProjectNameHelpers::gp($params, $orig)
    if !defined $val && defined $orig && !ref $orig && '' ne $orig;

  return $val;
}

# A model-names table beside the config it came from.
my $model_names_memo;

# The model's names for each name the API gives a path parameter, sorted, from
# every point the config declares. Derived once per config.
# (HashRef $config) -> HashRef[ArrayRef[Str]]
sub model_names {
  my ($config) = @_;
  return $model_names_memo->[1]
    if defined $config && $model_names_memo && $model_names_memo->[0] == $config;

  my %found;
  my $entities = ProjectNameHelpers::gp($config, 'entity');
  for my $entity (Voxgig::Struct::ismap($entities) ? values %$entities : ()) {
    my $ops = ProjectNameHelpers::gp($entity, 'op');
    for my $op (Voxgig::Struct::ismap($ops) ? values %$ops : ()) {
      my $points = ProjectNameHelpers::gp($op, 'points');
      for my $point (Voxgig::Struct::islist($points) ? @$points : ()) {
        my $pl = ProjectNameHelpers::gpath($point, 'args.params');
        for my $pd (Voxgig::Struct::islist($pl) ? @$pl : ()) {
          my $name = ProjectNameHelpers::gp($pd, 'name');
          my $orig = ProjectNameHelpers::gp($pd, 'orig');
          $found{$orig}{$name} = 1 if defined $name && !ref $name && '' ne $name &&
            defined $orig && !ref $orig && '' ne $orig;
        }
      }
    }
  }

  my %names = map { $_ => [sort keys %{ $found{$_} }] } keys %found;
  $model_names_memo = [$config, \%names];
  return \%names;
}

# The client's params option for a placeholder of a direct call's path, which
# has no point to name its parameter: under the first model name the API's
# name stands for, in sorted order, that the option holds, else the API's.
# (ProjectNameContext $ctx, Str $name) -> Any
sub direct_default {
  my ($ctx, $name) = @_;
  for my $model (@{ model_names($ctx->{config})->{$name} || [] }) {
    my $val = param_default($ctx, $model);
    return $val if defined $val;
  }
  return param_default($ctx, $name);
}

# A direct call's path parameters: the call's own, and the client's params
# option for each other placeholder its path names.
# (ProjectNameContext $ctx, Str $path, HashRef|undef $params) -> HashRef
sub direct_params {
  my ($ctx, $path, $params) = @_;
  my $out = { %{ $params || {} } };

  for my $name ((defined $path && !ref $path ? $path : '') =~ /\{([^{}\/]+)\}/g) {
    next if defined $out->{$name};
    my $val = direct_default($ctx, $name);
    $out->{$name} = $val if defined $val;
  }

  return $out;
}

# The arguments a point declares in one location, query or header, each with
# the name it travels under, the value this call passes in its match or else
# its data, and whether the entity's match holds that. It gives one only to a
# call through a binary handle, which takes none of its own; no stored data
# gives one.
# (ProjectNameContext $ctx, Str $kind) -> [Str $name, Str $wire, Any $val, Bool $held] list
sub call_args {
  my ($ctx, $kind) = @_;
  my @out;
  for my $ad (declared_args($ctx->{point}, $kind)) {
    my $name = ProjectNameHelpers::gp($ad, 'name');
    next unless defined $name && !ref $name && '' ne $name;
    my $wire = ProjectNameHelpers::gp($ad, 'orig');
    $wire = $name unless defined $wire && !ref $wire && '' ne $wire;
    my $val = ProjectNameHelpers::gp($ctx->{reqmatch} || {}, $name);
    $val = plain($val // ProjectNameHelpers::gp($ctx->{reqdata} || {}, $name));
    my $held = defined $val ? undef : _held_arg($ctx, $ctx->{point}, $ad);
    push @out, [$name, $wire, $val // $held, defined $held ? 1 : 0];
  }
  return @out;
}

# (HashRef|undef $point, Str $kind) -> HashRef list
sub declared_args {
  my ($point, $kind) = @_;
  my $defs = $point ? ProjectNameHelpers::gpath($point, "args.$kind") : undef;
  return Voxgig::Struct::islist($defs) ? @$defs : ();
}

# The query parameter of a name: the one sent under it, else the one the model calls so.
# (HashRef|undef $point, Str $name) -> HashRef|undef
sub query_arg {
  my ($point, $name) = @_;
  my @args = declared_args($point, 'query');
  for my $field ('orig', 'name') {
    my ($arg) = grep { $name eq (ProjectNameHelpers::gp($_, $field) // '') } @args;
    return $arg if defined $arg;
  }
  return undef;
}

# Whether a binary handle, or an upload session, makes the call.
# (ProjectNameContext $ctx) -> Bool
sub through_handle {
  my ($ctx) = @_;
  return ref $ctx->{ctrl} && defined $ctx->{ctrl}{transfer} ? 1 : 0;
}

# Whether a handle's read sends the entity's match as its data: any but a load.
# (ProjectNameContext $ctx) -> Bool
sub sends_match {
  my ($ctx) = @_;
  return through_handle($ctx) && 'read' eq ($ctx->{ctrl}{transfer}{direction} // '')
    && 'load' ne $ctx->{op}{name} ? 1 : 0;
}

# What the entity's match holds for an argument of a call through a handle, by
# its name or the name it is sent by, unless that is another argument's name.
# (ProjectNameContext $ctx, HashRef|undef $point, HashRef $arg) -> Any
sub _held_arg {
  my ($ctx, $point, $arg) = @_;
  return undef unless through_handle($ctx);
  my $val = ProjectNameHelpers::gp($ctx->{match}, ProjectNameHelpers::gp($arg, 'name'));
  my $orig = ProjectNameHelpers::gp($arg, 'orig');
  return plain($val) if defined $val || !defined $orig || ref $orig;
  my %named = map { (ProjectNameHelpers::gp($_, 'name') // '') => 1 }
    map { declared_args($point, $_) } qw(params query header cookie);
  return $named{$orig} ? undef : plain(ProjectNameHelpers::gp($ctx->{match}, $orig));
}

# That or, for a query argument, what the client's params option gives.
# (ProjectNameContext $ctx, HashRef|undef $point, Str $kind, HashRef $arg) -> Any
sub handle_arg {
  my ($ctx, $point, $kind, $arg) = @_;
  my $held = _held_arg($ctx, $point, $arg);
  return $held if defined $held || 'query' ne $kind || !through_handle($ctx);
  return param_default($ctx, ProjectNameHelpers::gp($arg, 'name'), ProjectNameHelpers::gp($arg, 'orig'));
}

1;
