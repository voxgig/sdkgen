# ProjectName SDK utility: graphql
#
# GraphQL transport. API-INDEPENDENT: every GraphQL SDK this generator
# produces uses this file unchanged. The API-specific part — which
# operations exist and what each one's document is — is model data,
# computed once by apidef and emitted into Config.
#
# Two jobs:
#
#   graphql_body   — build { query, variables } for a point, binding the
#                    op's arguments to the document's declared variables.
#
#   graphql_errors — lift a GraphQL failure into an SDK error. GraphQL
#                    reports failures as a top-level `errors` array under
#                    HTTP 200, so the status-driven path in result_basic
#                    never sees them.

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

# Content type every GraphQL-over-HTTP request uses.
our $GRAPHQL_CONTENT_TYPE = 'application/json';

# What a server calls an error's kind, less its separators, by the SDK's code.
my @GRAPHQL_KINDS = (
  [ request_notfound  => qr/NOTFOUND/ ],
  [ request_auth      => qr/AUTH|FORBIDDEN|ACCESSDENIED|INSUFFICIENTSCOPES/ ],
  [ request_ratelimit => qr/RATELIMIT|TOOMANY|THROTTLED/ ],
  [ request_invalid   => qr/BADUSERINPUT|VALIDATION|INVALID/ ],
);

# The SDK's code for a GraphQL error. A server names its kind in
# `extensions.code`, in `extensions.type` or beside the message in `type`; the
# first of them that says one listed above decides.
# (Any $gqlerr) -> Str
sub graphql_error_code {
  my ($gqlerr) = @_;

  my $ext = ProjectNameHelpers::gp($gqlerr, 'extensions');
  for my $kind (ProjectNameHelpers::gp($ext, 'code'), ProjectNameHelpers::gp($ext, 'type'),
    ProjectNameHelpers::gp($gqlerr, 'type')) {
    next if !defined $kind || ref $kind;
    (my $said = uc $kind) =~ s/[^A-Z0-9]//g;
    for my $known (@GRAPHQL_KINDS) {
      return $known->[0] if $said =~ $known->[1];
    }
  }

  return 'request_graphql';
}

# Build the request body for a GraphQL point.
#
# Variables come from the op's own arguments: a named variable binds to the
# like-named argument (`from`), and the input-object variable (empty
# `from`) takes the rest of the request data — which is what makes a
# generated create/update call look exactly like its REST equivalent.
# (ProjectNameContext $ctx) -> HashRef|undef
$REGISTRY{graphql_body} = sub {
  my ($ctx) = @_;

  my $gql = ProjectNameHelpers::gp($ctx->{point}, 'graphql');
  return undef unless ref($gql) eq 'HASH';

  # reqmatch/reqdata hold the caller's arguments for THIS call; data/match
  # hold the entity's current state. Which pair depends on whether the op
  # takes match or data input. A named variable falls back to the current
  # state, so updating a loaded entity with just {title} still binds the
  # stored id the mutation requires.
  my $datainput =
    $ctx->{op} && defined $ctx->{op}{input} && 'data' eq $ctx->{op}{input};
  my $reqsrc = $datainput ? $ctx->{reqdata} : $ctx->{reqmatch};
  my $datasrc = $datainput ? $ctx->{data} : $ctx->{match};
  $reqsrc = {} unless ref($reqsrc) eq 'HASH';
  $datasrc = {} unless ref($datasrc) eq 'HASH';

  my %variables;

  my $varlist = ProjectNameHelpers::gp($gql, 'vars');
  $varlist = [] unless ref($varlist) eq 'ARRAY';
  my %taken = map { $_ => 1 } '$action',
    grep { defined } map { ProjectNameHelpers::gp($_, 'from') } @$varlist;

  for my $spec (@$varlist) {
    next unless ref($spec) eq 'HASH';

    my $name = ProjectNameHelpers::gp($spec, 'name');
    my $from = ProjectNameHelpers::gp($spec, 'from');
    next unless defined $name;

    if (!defined $from || '' eq $from) {
      # The input object IS the request body, less the action selector, an
      # SDK-side point discriminator, and each name another variable takes.
      my %body;
      for my $k (keys %$reqsrc) {
        $body{$k} = $reqsrc->{$k} unless $taken{$k};
      }
      $variables{$name} = \%body;
      next;
    }

    # Only send variables the caller actually supplied: sending an explicit
    # null would clear a field on many APIs.
    my $val = ProjectNameHelpers::gp($reqsrc, $from);
    $val = ProjectNameHelpers::gp($datasrc, $from) unless defined $val;
    $variables{$name} = $val if defined $val;
  }

  return {
    query     => ProjectNameHelpers::gp($gql, 'doc'),
    variables => \%variables,
  };
};

# Inspect a decoded GraphQL response body and record a failure when the
# server reported one. Returns true when an error was recorded.
#
# Partial data (`data` alongside `errors`) is treated as failure: the REST
# surface has no partial-success concept, and silently returning half an
# object would be worse than failing.
# (ProjectNameContext $ctx) -> Bool
$REGISTRY{graphql_errors} = sub {
  my ($ctx) = @_;

  my $result = $ctx->{result};
  return 0 unless $result && $ctx->{point};

  my $kind = ProjectNameHelpers::gp($ctx->{point}, 'kind');
  return 0 unless defined $kind && 'graphql' eq $kind;

  my $errors = ProjectNameHelpers::gp($result->{body}, 'errors');
  return 0 unless ref($errors) eq 'ARRAY' && 0 < scalar(@$errors);

  my $first = $errors->[0];
  my $msg = ProjectNameHelpers::gp($first, 'message');
  $msg = 'graphql error' unless defined $msg && '' ne $msg;
  $msg = $msg . ' (+' . (scalar(@$errors) - 1) . ' more)'
    if 1 < scalar(@$errors);

  $result->{err} =
    $ctx->make_error(graphql_error_code($first), 'graphql: ' . $msg);
  $result->{ok} = 0;

  return 1;
};

1;
