# ProjectName SDK utility: result_basic

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# A 401 or 403 to a request the auth step marked as sent without a
# credential names the options the scheme takes that the client has not set,
# or says auth is switched off. No mark, no hint.
my $credential_hint = sub {
  my ($ctx, $status) = @_;
  my $mark = ref($ctx->{out}) eq 'HASH' ? $ctx->{out}{credential} : undef;
  $mark = {} unless Voxgig::Struct::ismap($mark);
  my $needs = Voxgig::Struct::islist($mark->{needs}) ? $mark->{needs} : [];
  my $unset = Voxgig::Struct::islist($mark->{unset}) ? $mark->{unset} : [];
  return '' if ($status != 401 && $status != 403)
    || !ProjectNameHelpers::is_false($mark->{sent}) || !@$needs;
  return ': auth is switched off for this client' if ProjectNameHelpers::is_true($mark->{off});
  my $named = 2 < @$unset ? join(', ', @$unset[0 .. $#$unset - 1]) . " and $unset->[-1]"
    : join(' and ', @$unset);
  my $feature = $mark->{feature};
  my @missing = (
    (@$unset ? ("the $named" . (1 < @$unset ? ' options are' : ' option is') . ' not set') : ()),
    (defined $feature && !ref $feature ? ("the $feature feature is not active") : ()),
  );
  return @missing ? ': ' . join(1 < @$unset ? ', and ' : ' and ', @missing) : '';
};

# (ProjectNameContext $ctx) -> ProjectNameResult|undef
$REGISTRY{result_basic} = sub {
  my ($ctx) = @_;
  my $response = $ctx->{response};
  my $result = $ctx->{result};
  if ($result && $response) {
    $result->{status} = $response->{status};
    $result->{status_text} = $response->{status_text};
    if (($result->{status} || 0) >= 400) {
      my $msg = "request: $result->{status}: $result->{status_text}"
        . $credential_hint->($ctx, $result->{status});
      if ($result->{err}) {
        my $prev = (Scalar::Util::blessed($result->{err})
          && $result->{err}->isa('ProjectNameError'))
          ? $result->{err}{msg} : "$result->{err}";
        $result->{err} = $ctx->make_error('request_status', "$prev: $msg");
      }
      else {
        $result->{err} = $ctx->make_error('request_status', $msg);
      }
    }
    elsif ($response->{err}) {
      $result->{err} = $response->{err};
    }
  }
  return $result;
};

1;
