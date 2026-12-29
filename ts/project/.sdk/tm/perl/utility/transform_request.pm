# ProjectName SDK utility: transform_request

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/param.pm"));
require(Cwd::abs_path("$__dir/plain.pm"));
require(Cwd::abs_path("$__dir/transform_response.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# `$action` selects the point (see make_point); it is never an API field, so
# the body is a copy without it. The caller's hash is left untouched.
my $omit = sub {
  my ($reqdata, @names) = @_;
  return $reqdata unless 'HASH' eq ref $reqdata && grep { exists $reqdata->{$_} } @names;
  my %body = %$reqdata;
  delete @body{@names};
  return \%body;
};

my $strip_action = sub { $omit->($_[0], '$action') };

my $field_arg = sub {
  my ($ctx, $name) = @_;
  for my $kind (qw(header cookie query)) {
    my $defs = $ctx->{point} ? ProjectNameHelpers::gpath($ctx->{point}, "args.$kind") : undef;
    next unless Voxgig::Struct::islist($defs);
    for my $ad (@$defs) {
      my $n = ProjectNameHelpers::gp($ad, 'name');
      return 1 if defined $n && !ref $n && $n eq $name &&
        ProjectNameHelpers::rb_truthy(ProjectNameHelpers::gp($ad, 'field'));
    }
  }
  return 0;
};

# A header, cookie or query argument travels where prepare_headers or
# prepare_query sends it, and a `path` one in the URL, so the body is built
# from the request data without it, unless the point marks it as a field the
# body keeps.
my $routed_arg_names = sub {
  my ($ctx) = @_;
  return grep { !$field_arg->($ctx, $_) } map { $_->[0] }
    map { ProjectNameUtilities::call_args($ctx, $_) } ('header', 'cookie', 'query', 'path');
};

# The [original, canonical] name pairs of a request transform that maps each
# top-level body field to one request data field; undef for any other shape.
my $body_fields = sub {
  my ($reqform) = @_;
  return undef unless 'HASH' eq ref $reqform && %$reqform;
  my @fields;
  for my $key (sort keys %$reqform) {
    my $val = $reqform->{$key};
    return undef unless defined $val && !ref $val && $val =~ /\A`reqdata\.([A-Za-z_][A-Za-z0-9_]*)`\z/;
    push @fields, [$key, $1];
  }
  return \@fields;
};

# The request data with each field given only under its original name copied
# to its canonical name, which the transform reads.
my $canonical = sub {
  my ($data, $fields) = @_;
  return $data unless $fields && 'HASH' eq ref $data;
  my $out = $data;
  for my $f (@$fields) {
    my ($orig, $canon) = @$f;
    next unless $orig ne $canon && !defined $data->{$canon} && defined $data->{$orig};
    $out = { %$data } if $out == $data;
    $out->{$canon} = $data->{$orig};
  }
  return $out;
};

# Every name, in either spelling, of a point's arguments and its id alias.
my $point_names = sub {
  my ($point) = @_;
  my %names;
  return \%names unless $point;
  for my $kind (qw(params header cookie query)) {
    my $defs = ProjectNameHelpers::gpath($point, "args.$kind");
    next unless Voxgig::Struct::islist($defs);
    for my $ad (@$defs) {
      for my $key (qw(name orig)) {
        my $n = ProjectNameHelpers::gp($ad, $key);
        $names{$n} = 1 if defined $n && !ref $n;
      }
    }
  }
  my $alias = ProjectNameHelpers::gp($point, 'alias');
  if ('HASH' eq ref $alias) {
    for my $key (keys %$alias) {
      $names{$key} = 1;
      $names{$alias->{$key}} = 1 if defined $alias->{$key} && !ref $alias->{$key};
    }
  }
  return \%names;
};

# A field the point neither sends nor routes keeps the name the caller gave.
my $pass_through = sub {
  my ($ctx, $data, $body, $fields) = @_;
  my $kind = $ctx->{point} ? ProjectNameHelpers::gpath($ctx->{point}, 'body.kind') : undef;
  return $body unless $fields && 'HASH' eq ref $data && 'HASH' eq ref $body;
  return $body if defined $kind && !ref $kind && ($kind eq 'form' || $kind eq 'multipart');
  my $known = $point_names->($ctx->{point});
  $known->{$_->[0]} = $known->{$_->[1]} = 1 for @$fields;
  for my $key (keys %$data) {
    next if exists $body->{$key} || $known->{$key} || '$' eq substr($key, 0, 1);
    $body->{$key} = $data->{$key};
  }
  return $body;
};

# The request data read the way the transform reads it, as a copy holding each
# field of a flat transform under its canonical name only.
# (HashRef|undef $point, HashRef $data) -> HashRef
sub canonical_request {
  my ($point, $data) = @_;
  my $transform = $point ? ProjectNameHelpers::to_map(ProjectNameHelpers::gp($point, 'transform')) : undef;
  my $fields = $transform ? $body_fields->(ProjectNameHelpers::gp($transform, 'req')) : undef;
  return $data unless $fields && 'HASH' eq ref $data;
  my %out = %{ $canonical->($data, $fields) };
  my %canons = map { $_->[1] => 1 } @$fields;
  delete $out{$_->[0]} for grep { !$canons{$_->[0]} } @$fields;
  return \%out;
}

# (ProjectNameContext $ctx) -> Any
$REGISTRY{transform_request} = sub {
  my ($ctx) = @_;
  my $spec = $ctx->{spec};
  my $point = $ctx->{point};
  $spec->{step} = 'reqform' if $spec;
  my $data = $omit->($ctx->{reqdata}, $routed_arg_names->($ctx));
  # A hook may have set it.
  $data = record($data) // $data;
  my $transform = ProjectNameHelpers::to_map(ProjectNameHelpers::gp($point, 'transform'));
  return $strip_action->($data) unless $transform;
  my $reqform = ProjectNameHelpers::gp($transform, 'req');
  return $strip_action->($data) unless ProjectNameHelpers::rb_truthy($reqform);
  my $path = form_path($reqform);
  # A copy, since a step or a hook may write into the body.
  return $strip_action->(Voxgig::Struct::clone(Voxgig::Struct::getpath({ 'reqdata' => $data }, $path)))
    if defined $path;
  my $fields = $body_fields->($reqform);
  my $body = Voxgig::Struct::transform({ 'reqdata' => $canonical->($data, $fields) }, $reqform);
  return $strip_action->($pass_through->($ctx, $data, $body, $fields));
};

1;
