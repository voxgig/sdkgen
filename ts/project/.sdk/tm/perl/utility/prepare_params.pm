# ProjectName SDK utility: prepare_params

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# (ProjectNameContext $ctx) -> HashRef
$REGISTRY{prepare_params} = sub {
  my ($ctx) = @_;
  my $utility = $ctx->{utility};
  my $point = $ctx->{point};
  my $params = [];
  if ($point) {
    my $args = ProjectNameHelpers::gp($point, 'args');
    if (Voxgig::Struct::ismap($args)) {
      my $p = ProjectNameHelpers::gp($args, 'params');
      $params = $p if Voxgig::Struct::islist($p);
    }
  }
  my $out = {};
  for my $pd (@$params) {
    next unless Voxgig::Struct::ismap($pd);
    my $name = ProjectNameHelpers::gp($pd, 'name');
    next unless defined $name && !ref $name && '' ne $name;
    my $val = $utility->{param}->($ctx, $pd);
    $out->{$name} = $val if ProjectNameHelpers::rb_truthy($val);
  }
  return $out;
};

1;
