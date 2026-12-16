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

  return $val;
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
# the name it travels under and the value this call passes in its match or
# else its data. Unlike a path parameter, the entity's stored match and data
# never supply one.
# (ProjectNameContext $ctx, Str $kind) -> ArrayRef[[Str $name, Str $wire, Any $val]]
sub call_args {
  my ($ctx, $kind) = @_;
  my $defs = $ctx->{point} ? ProjectNameHelpers::gpath($ctx->{point}, "args.$kind") : undef;
  return () unless Voxgig::Struct::islist($defs);
  my @out;
  for my $ad (@$defs) {
    my $name = ProjectNameHelpers::gp($ad, 'name');
    next unless defined $name && !ref $name && '' ne $name;
    my $wire = ProjectNameHelpers::gp($ad, 'orig');
    $wire = $name unless defined $wire && !ref $wire && '' ne $wire;
    my $val = ProjectNameHelpers::gp($ctx->{reqmatch} || {}, $name);
    $val = ProjectNameHelpers::gp($ctx->{reqdata} || {}, $name) unless defined $val;
    push @out, [$name, $wire, $val];
  }
  return @out;
}

1;
