# ProjectName SDK utility: make_spec

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../core/spec.pm"));
require(Cwd::abs_path("$__dir/prepare_method.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/option.pm"));
require(Cwd::abs_path("$__dir/prepare_headers.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# (ProjectNameContext $ctx) -> (ProjectNameSpec|undef, ProjectNameError|undef)
$REGISTRY{make_spec} = sub {
  my ($ctx) = @_;

  if ($ctx->{out}{spec}) {
    my $preset = $ctx->{out}{spec};
    # A PreSpec hook (validate) rejects the operation by placing its error
    # here; the pipeline raises it, and ctx.spec stays a request spec.
    return (undef, $preset)
      if Scalar::Util::blessed($preset) && $preset->isa('ProjectNameError');
    $ctx->{spec} = $preset;
    return ($ctx->{spec}, undef);
  }

  my $point = $ctx->{point};
  my $utility = $ctx->{utility};

  my $base = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{base});
  $base = '' unless defined $base;
  my $prefix = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'path.prefix'});
  $prefix = '' unless defined $prefix;
  my $suffix = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'path.suffix'});
  $suffix = '' unless defined $suffix;

  my $parts = [];
  $parts = ProjectNameHelpers::gp($point, 'parts') if $point;
  $parts = [] unless Voxgig::Struct::islist($parts);

  $ctx->{spec} = ProjectNameSpec->new({
    'base' => $base, 'prefix' => $prefix, 'parts' => $parts,
    'suffix' => $suffix, 'step' => 'start',
  });

  $ctx->{spec}{method} = $utility->{prepare_method}->($ctx);

  unless (ProjectNameOption::allows(
    ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{allowmethod}), $ctx->{spec}{method})) {
    my $allow_method = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'allow.method'});
    $allow_method = Voxgig::Struct::islist($allow_method)
      ? join(',', map { defined $_ && !ref $_ ? $_ : '' } @$allow_method) : '';
    my $shown = $ctx->{spec}{method} // '';
    return (undef, $ctx->make_error('spec_method_allow', "Method \"$shown\" not allowed by SDK option "
      . $ProjectNameOption::OPTION{'allow.method'}{path} . " value: \"$allow_method\""));
  }

  $ctx->{spec}{params} = $utility->{prepare_params}->($ctx);
  $ctx->{spec}{query} = $utility->{prepare_query}->($ctx);
  $ctx->{spec}{headers} = $utility->{prepare_headers}->($ctx);

  # A call's accept names one declared response type, and wins over the client's.
  my $want = ref $ctx->{ctrl} ? $ctx->{ctrl}{accept} : undef;
  if (defined $want) {
    my $accept = ProjectNameUtilities::chosen_media($ctx->{point}, $want);
    unless (defined $accept) {
      my $declared = join(', ', ProjectNameUtilities::declared_media($ctx->{point}));
      return (undef, $ctx->make_error('spec_accept_undeclared',
        'Accept "' . $want . '" is not a response type operation "' . $ctx->{op}{name}
        . '" declares (declared: ' . ('' eq $declared ? 'none' : $declared) . ').'));
    }
    my $headers = ref $ctx->{spec}{headers} eq 'HASH' ? $ctx->{spec}{headers} : {};
    delete $headers->{$_} for grep { 'accept' eq lc $_ } keys %$headers;
    $headers->{accept} = $accept;
    $ctx->{spec}{headers} = $headers;
  }

  my $pkind = ProjectNameHelpers::gp($ctx->{point}, 'kind');
  if (defined $pkind && 'graphql' eq $pkind) {
    # GraphQL addresses one endpoint: no path parts, no query string, and
    # the body carries the operation. prepare_body is skipped deliberately
    # — it builds only a REST body, whereas every GraphQL op
    # posts one, including load/list/remove.
    $ctx->{spec}{body} = $utility->{graphql_body}->($ctx);
    $ctx->{spec}{path} = '';
    # prepare_query already copied the op's match arguments into the query
    # string. Those same values are bound as operation variables, so
    # leaving them would send /graphql?id=i1.
    $ctx->{spec}{query} = {};
    $ctx->{spec}{headers}{'content-type'} =
      $ProjectNameUtilities::GRAPHQL_CONTENT_TYPE;
  }
  else {
    my $body = $utility->{prepare_body}->($ctx);
    return (undef, $body) if Scalar::Util::blessed($body) && $body->isa('ProjectNameError');
    $ctx->{spec}{body} = $body;
    $ctx->{spec}{path} = $utility->{prepare_path}->($ctx);
  }

  $ctx->{ctrl}{explain}{spec} = $ctx->{spec} if $ctx->{ctrl}{explain};

  # Whatever prepare_auth sets in the query, under whichever name, is a
  # credential, and so is what the caller sends under a scheme's name.
  my %query = %{ $ctx->{spec}{query} || {} };

  my ($spec, $err) = $utility->{prepare_auth}->($ctx);
  return (undef, $err) if $err;

  my $same = sub {
    my ($was, $now) = @_;
    return !defined $now unless defined $was;
    return 0 if !defined $now || ref $was ne ref $now;
    return ref $now ? $was == $now : $was eq $now;
  };
  my $now = $spec->{query} || {};
  my %names = map { ($_ => 1) } credential_names($ctx, config_sets($ctx));
  $spec->{authquery} = [ grep {
    !exists $query{$_} || !$same->($query{$_}, $now->{$_}) || $names{ placed('query', $_) }
  } sort keys %$now ];

  $ctx->{spec} = $spec;
  return ($spec, undef);
};

1;
