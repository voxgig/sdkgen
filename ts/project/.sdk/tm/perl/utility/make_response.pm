# ProjectName SDK utility: make_response

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/transfer.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# (ProjectNameContext $ctx) -> (ProjectNameResponse|undef, ProjectNameError|undef)
$REGISTRY{make_response} = sub {
  my ($ctx) = @_;
  return ($ctx->{out}{response}, undef) if $ctx->{out}{response};

  my $utility = $ctx->{utility};
  my $spec = $ctx->{spec};
  my $result = $ctx->{result};
  my $response = $ctx->{response};

  return (undef, $ctx->make_error('response_no_spec',
    'Expected context spec property to be defined.')) unless $spec;
  return (undef, $ctx->make_error('response_no_response',
    'Expected context response property to be defined.')) unless $response;
  return (undef, $ctx->make_error('response_no_result',
    'Expected context result property to be defined.')) unless $result;

  $spec->{step} = 'response';
  $utility->{result_basic}->($ctx);
  $utility->{result_headers}->($ctx);
  $utility->{result_body}->($ctx);

  # GraphQL reports failures as a top-level `errors` array under HTTP 200,
  # so result_basic's status check never sees them. Lift them here, before
  # the response transform tries to unwrap data that is not there.
  $utility->{graphql_errors}->($ctx);

  $utility->{transform_response}->($ctx);

  # A transfer that goes on from what this answer holds, such as a link.
  my $answered = (call_transfer($ctx) || {})->{answered};
  if (!defined $result->{err} && ref $answered eq 'CODE' && !eval { $answered->($ctx); 1 }) {
    my $err = $@;
    $result->{err} = ProjectNameHelpers::cancelled($ctx->{ctrl}{signal})
      ? $ctx->make_error('request_aborted', 'request aborted') : $err;
  }

  $result->{ok} = 1 if !defined $result->{err};
  $ctx->{ctrl}{explain}{result} = $result if $ctx->{ctrl}{explain};

  return ($response, undef);
};

1;
