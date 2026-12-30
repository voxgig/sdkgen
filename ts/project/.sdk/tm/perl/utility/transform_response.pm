# ProjectName SDK utility: transform_response

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/result_body.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# The path of a transform that is one plain path: it reads a value and shapes
# none, so its reader takes the value as it stands.
# (Any $form) -> Str|undef
sub form_path {
  my ($form) = @_;
  return defined $form && !ref $form && $form =~ /\A`([^`\$.]+(?:\.[^`\$.]+)*)`\z/ ? $1 : undef;
}

# (ProjectNameContext $ctx) -> Any
$REGISTRY{transform_response} = sub {
  my ($ctx) = @_;
  my $spec = $ctx->{spec};
  my $result = $ctx->{result};
  my $point = $ctx->{point};
  $spec->{step} = 'resform' if $spec;
  return undef if !$result || !$result->{ok};
  return $result->{resdata} = $result->{body} if is_event_record($ctx);
  my $transform = ProjectNameHelpers::to_map(ProjectNameHelpers::gp($point, 'transform'));
  return undef unless $transform;
  my $resform = ProjectNameHelpers::gp($transform, 'res');
  return undef unless ProjectNameHelpers::rb_truthy($resform);
  my $source = {
    'ok' => Voxgig::Struct::jbool($result->{ok} ? 1 : 0),
    'status' => $result->{status},
    'statusText' => $result->{status_text},
    'headers' => $result->{headers},
    'body' => $result->{body},
    'err' => $result->{err},
    'resdata' => $result->{resdata},
    'resmatch' => $result->{resmatch},
  };
  my $path = form_path($resform);
  my $resdata = defined $path ? Voxgig::Struct::getpath($source, $path) : Voxgig::Struct::transform($source, $resform);
  # A reference that resolves to nothing gives struct's no-value sentinel,
  # which is truthy: an update would take it for data.
  $resdata = undef if Voxgig::Struct::is_none($resdata);
  $result->{resdata} = $resdata;
  return $resdata;
};

1;
