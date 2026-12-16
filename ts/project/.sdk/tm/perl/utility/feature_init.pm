# ProjectName SDK utility: feature_init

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

# (ProjectNameContext $ctx, ProjectNameBaseFeature $f) -> undef
$REGISTRY{feature_init} = sub {
  my ($ctx, $f) = @_;
  my $fopts = ProjectNameOption::feature_options($ctx, $f->get_name);
  $f->init($ctx, $fopts) if ProjectNameHelpers::is_true($fopts->{active});
  return;
};

1;
