# ProjectName SDK utility: make_url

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

  # join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
  my $path = defined $spec->{path} && !ref $spec->{path} ? $spec->{path} : '';
  my ($route) = part_url($path);
  my $tail = substr($path, length $route);
  my $url = Voxgig::Struct::join([$spec->{base}, $spec->{prefix}, $route, $spec->{suffix}], '/', 1);
  if ($spec->{followed}) {
    my $lead = '' eq $spec->{base} ? qr{\A/+} : qr{\A/};
    $url = $spec->{base} . '/' . ($route =~ s{$lead}{}r);
  }
  my $handled = through_handle($ctx);
  my $resmatch = $handled ? { %{ $ctx->{match} || {} } } : {};

  # Sent with the request, never recorded as the entity's match.
  my %authquery = map { $_ => 1 } @{ $spec->{authquery} || [] };

  # A route ending in a slash keeps it, as defined or as passed to direct(), for
  # Django, and a host with no path takes /, or luasocket reads a query as the host.
  # A followed link keeps its own ending, whatever the route's.
  my $orig = $ctx->{point} && !$spec->{followed} ? ProjectNameHelpers::gp($ctx->{point}, 'orig') : undef;
  my $slashed = grep { defined $_ && !ref $_ && (part_url($_))[0] =~ m{/\z} } $orig, $path;
  $url .= '/' if $slashed
    && !(defined $spec->{suffix} && '' ne $spec->{suffix}) && $url !~ m{/\z};
  my $authority = index($url, '://');
  $url .= '/' if 0 < $authority && substr($url, $authority + 3) !~ m{[/?#]};

  my $param_items = Voxgig::Struct::items($spec->{params});
  if ($param_items) {
    for my $item (@$param_items) {
      my ($key, $val) = @$item;
      my @sent = map { ProjectNameHelpers::wire_text($_) } simple_items($val);
      if (@sent && defined $key && !ref $key) {
        my $placeholder = '{' . $key . '}';
        my $text = join(',', @sent);
        # A whole . or .. in the route is a dot segment, which moves the request to another one.
        return ('', $ctx->make_error('url_param_invalid',
          'URL path parameter ' . $key . ' cannot be "' . $text . '".'))
          if -1 != index($url, $placeholder) && ('.' eq $text || '..' eq $text);
        my $encoded = join(',', map { ProjectNameHelpers::escurl($_) } @sent);
        s/\Q$placeholder\E/$encoded/g for $url, $tail;
        $resmatch->{$key} = $val;
      }
    }
  }

  # A placeholder left in the route would send the request to the wrong route.
  # The base's own placeholders are server variables, resolved with the options.
  my $base = defined $spec->{base} && !ref $spec->{base} ? $spec->{base} : '';
  $base =~ s{/+\z}{};
  my @unfilled = ((0 == index($url, $base) ? substr($url, length $base) : $url) . $tail) =~ /(\{[^{}\/]+\})/g;
  return ('', $ctx->make_error('url_param_missing',
    'URL path has no value for ' . join(', ', @unfilled) . '.')) if @unfilled;

  # Append query string from spec.query.
  my (undef, $own, $fragment) = part_url($tail);
  $url .= $own;
  my $qsep = '' eq $own ? '?' : $own =~ /[?&]\z/ ? '' : '&';
  my $query_items = Voxgig::Struct::items($spec->{query});
  if ($query_items) {
    for my $item (@$query_items) {
      my ($key, $val) = @$item;
      if (ProjectNameHelpers::given($val) && defined $key && !ref $key) {
        for my $pair (_make_url_query_pairs($ctx, $key, $val)) {
          $url .= $qsep . $pair;
          $qsep = '&';
        }
        $resmatch->{$key} = $val unless $handled || $authquery{$key};
      }
    }
  }

  # A read that sends the match leaves it as it was.
  $result->{resmatch} = $resmatch unless sends_match($ctx);
  return ($url . $fragment, undef);
};

# A URL's or a path's route, its query with the ?, and its fragment with the #.
sub part_url { return $_[0] =~ /\A([^?#]*)(\??[^#]*)(.*)\z/s }

my %MAKE_URL_QUERY_DELIMITER = (
  spaceDelimited => '%20', pipeDelimited => '%7C', tabDelimited => '%09',
);

sub _make_url_esc { return ProjectNameHelpers::escurl(ProjectNameHelpers::wire_text($_[0])) }

# A query value as its parameter's style and explode send it, where OpenAPI's
# default is form and exploded. An empty list or map sends nothing.
sub _make_url_query_pairs {
  my ($ctx, $key, $val) = @_;
  my $islist = Voxgig::Struct::islist($val);
  return (_make_url_esc($key) . '=' . _make_url_esc($val)) unless is_plain_node($val);
  # A name that a followed link repeats goes out as the link has it.
  my $arg = $ctx->{spec}{followed} ? undef : query_arg($ctx->{point}, $key);
  my $style = defined $arg ? ProjectNameHelpers::gp($arg, 'style') : undef;
  $style = 'form' unless defined $style && !ref $style;
  my $explode = defined $arg ? ProjectNameHelpers::gp($arg, 'explode') : undef;
  $explode = (Voxgig::Struct::is_jbool($explode) || 'JSON::PP::Boolean' eq ref $explode)
    ? ($explode ? 1 : 0) : ('form' eq $style ? 1 : 0);
  my (@pairs, @parts);
  if ('deepObject' eq $style) {
    my $brackets = sub { map { _make_url_esc($_->[0]) . '=' . _make_url_esc($_->[1]) } deep_pairs(@_) };
    return $brackets->($key, $val) if $islist;
    for my $item (@{ Voxgig::Struct::items($val) }) {
      my ($name, $v) = ($key . '[' . $item->[0] . ']', $item->[1]);
      if (is_flat($v)) {
        # A list of plain values under a name of the map is one text, with commas.
        my @sent = map { _make_url_esc($_) } simple_items($v);
        push @pairs, _make_url_esc($name) . '=' . join('%2C', @sent) if @sent;
      } else {
        push @pairs, $brackets->($name, ProjectNameHelpers::given($v) ? $v : '');
      }
    }
    return @pairs;
  }
  for my $item (@{ Voxgig::Struct::items($val) }) {
    my ($k, $v) = @$item;
    if ($explode) {
      push @pairs, _make_url_esc($islist ? $key : $k) . '=' . _make_url_esc($v);
    } elsif ($islist) {
      push @parts, _make_url_esc($v);
    } else {
      push @parts, _make_url_esc($k), _make_url_esc($v);
    }
  }
  push @pairs, _make_url_esc($key) . '=' . join($MAKE_URL_QUERY_DELIMITER{$style} // ',', @parts)
    if @parts;
  return @pairs;
}

1;
