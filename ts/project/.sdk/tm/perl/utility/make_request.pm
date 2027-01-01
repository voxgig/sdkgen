# ProjectName SDK utility: make_request

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/response.pm"));
require(Cwd::abs_path("$__dir/../core/result.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/fetcher.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# (ProjectNameContext $ctx) -> (ProjectNameResponse|undef, ProjectNameError|undef)
$REGISTRY{make_request} = sub {
  my ($ctx) = @_;
  my $preset = $ctx->{out}{request};
  # A PreRequest hook (binary's read and write switches) refuses the request
  # by placing its error here.
  return (undef, $preset) if Scalar::Util::blessed($preset) && $preset->isa('ProjectNameError');
  return ($preset, undef) if $preset;

  my $spec = $ctx->{spec};
  my $utility = $ctx->{utility};
  my $response = ProjectNameResponse->new({});
  my $result = ProjectNameResult->new({});
  $ctx->{result} = $result;

  return (undef, $ctx->make_error('request_no_spec',
    'Expected context spec property to be defined.')) unless $spec;

  my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  if ($err) {
    $response->{err} = $err;
    $ctx->{response} = $response;
    $spec->{step} = 'postrequest';
    return ($response, undef);
  }

  my $plan = $spec->{body};
  $plan = undef unless Scalar::Util::blessed($plan) && $plan->isa('ProjectNameBodyPlan');

  # Not the transfer record, which later holds an in-memory read's bytes.
  if ($ctx->{ctrl}{explain}) {
    my %shown = (%$fetchdef, $plan ? (body => $plan) : ());
    delete @shown{qw(transfer reopen)};
    $ctx->{ctrl}{explain}{fetchdef} = \%shown;
  }

  # What the transport is handed, for the hooks after this step.
  $ctx->{out}{fetchdef} = $fetchdef;

  $spec->{step} = 'prerequest';
  my $url = defined $fetchdef->{url} ? $fetchdef->{url} : '';
  my $signal = $ctx->{ctrl}{signal};
  my $fetched;
  my $fetch_err = ProjectNameHelpers::cancelled($signal) ? 1
    : $plan ? $plan->check_empty($fetchdef->{body}) : undef;
  unless ($fetch_err) {
    my $ask = sub { $utility->{fetcher}->($ctx, $url, $fetchdef) };
    my $ready = (call_transfer($ctx) || {})->{ready};
    ($fetched, $fetch_err) = ref $ready eq 'CODE' ? $ready->($ctx, $fetchdef->{method}, $ask) : $ask->();
  }

  # The transport runs to its end: a request whose signal cancelled
  # meanwhile is cancelled, whatever the transport returned for it.
  if (ProjectNameHelpers::cancelled($signal)) {
    ProjectNameUtilities::cancel_body($fetched);
    $response->{err} = $ctx->make_error('request_aborted', 'request aborted');
  }
  elsif ($fetch_err) {
    ProjectNameUtilities::cancel_body($fetched);
    $response->{err} = $fetch_err;
  }
  elsif (!defined $fetched) {
    $response = ProjectNameResponse->new({
      'err' => $ctx->make_error('request_no_response', 'response: undefined'),
    });
  }
  elsif (Voxgig::Struct::ismap($fetched)) {
    my $answered = $fetched->{url};
    $ctx->{out}{answerUrl} = defined $answered && !ref $answered && '' ne $answered ? $answered : $url;
    ProjectNameUtilities::register_location($ctx, $url, $fetched);
    $response = ProjectNameResponse->new($fetched);
  }
  else {
    $response->{err} = $ctx->make_error('request_invalid_response', 'response: invalid type');
  }

  # A source that failed while the transport read it says why; the
  # transport's own report names only itself.
  if ($plan) {
    $response->{err} = $plan->failure if defined $plan->failure && defined $response->{err};
    $plan->release;
    # What reads the body holds the context, which is not to hold that.
    my %kept = (%$fetchdef, body => $plan);
    delete $kept{reopen};
    $ctx->{out}{fetchdef} = \%kept;
  }

  $spec->{step} = 'postrequest';
  $ctx->{response} = $response;
  return ($response, undef);
};

1;
