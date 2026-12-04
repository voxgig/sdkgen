# ProjectName SDK utility: make_url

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

# (ProjectNameContext $ctx) -> (Str, ProjectNameError|undef)
$REGISTRY{make_url} = sub {
  my ($ctx) = @_;
  my $spec = $ctx->{spec};
  my $result = $ctx->{result};

  return ('', $ctx->make_error('url_no_spec',
    'Expected context spec property to be defined.')) unless $spec;
  return ('', $ctx->make_error('url_no_result',
    'Expected context result property to be defined.')) unless $result;

  my $url = Voxgig::Struct::join(
    [$spec->{base}, $spec->{prefix}, $spec->{path}, $spec->{suffix}], '/', 1);
  my $resmatch = {};

  # Sent with the request, never recorded as the entity's match.
  my %authquery = map { $_ => 1 } @{ $spec->{authquery} || [] };

  # A route ending in a slash keeps it, as defined or as passed to direct(), for
  # Django, and a host with no path takes /, or luasocket reads a query as the host.
  my $orig = $ctx->{point} ? ProjectNameHelpers::gp($ctx->{point}, 'orig') : undef;
  my $slashed = grep { defined $_ && !ref $_ && m{/\z} } $orig, $spec->{path};
  $url .= '/' if $slashed
    && !(defined $spec->{suffix} && '' ne $spec->{suffix}) && $url !~ m{/\z};
  my $authority = index($url, '://');
  $url .= '/' if 0 < $authority && substr($url, $authority + 3) !~ m{[/?#]};

  my $param_items = Voxgig::Struct::items($spec->{params});
  if ($param_items) {
    for my $item (@$param_items) {
      my ($key, $val) = @$item;
      if (ProjectNameHelpers::rb_truthy($val) && defined $key && !ref $key) {
        my $placeholder = '{' . $key . '}';
        # A whole . or .. is a dot segment, which moves the request to another route.
        return ('', $ctx->make_error('url_param_invalid',
          'URL path parameter ' . $key . ' cannot be "' . $val . '".'))
          if '.' eq "$val" || '..' eq "$val";
        my $encoded = Voxgig::Struct::escurl("$val");
        $url =~ s/\Q$placeholder\E/$encoded/g;
        $resmatch->{$key} = $val;
      }
    }
  }

  # A placeholder left in the route would send the request to the wrong route.
  # The base's own placeholders are server variables, resolved with the options.
  my $base = defined $spec->{base} && !ref $spec->{base} ? $spec->{base} : '';
  $base =~ s{/+\z}{};
  my $route = 0 == index($url, $base) ? substr($url, length $base) : $url;
  my @unfilled = $route =~ /(\{[^{}\/]+\})/g;
  return ('', $ctx->make_error('url_param_missing',
    'URL path has no value for ' . join(', ', @unfilled) . '.')) if @unfilled;

  # Append query string from spec.query.
  my $qsep = '?';
  my $query_items = Voxgig::Struct::items($spec->{query});
  if ($query_items) {
    for my $item (@$query_items) {
      my ($key, $val) = @$item;
      if (ProjectNameHelpers::rb_truthy($val) && defined $key && !ref $key) {
        $url .= $qsep . Voxgig::Struct::escurl("$key") . '=' . Voxgig::Struct::escurl("$val");
        $qsep = '&';
        $resmatch->{$key} = $val unless $authquery{$key};
      }
    }
  }

  $result->{resmatch} = $resmatch;
  return ($url, undef);
};

1;
