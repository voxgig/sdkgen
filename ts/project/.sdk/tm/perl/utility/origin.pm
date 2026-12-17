# ProjectName SDK utility: origin

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Hash::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/option.pm"));

package ProjectNameUtilities;

# Scheme, host and port, as the redirect loops compare them.
# (Str $url) -> Str
sub origin_of {
  my ($url) = @_;
  my ($scheme, $host, $port) = lc($url) =~ m{\A([^:/?#]+)://(?:[^@/?#]*@)?(\[[^\]]*\]|[^:/?#]*)(?::(\d+))?};
  return join ':', $scheme // '', $host // '', $port // ('https' eq ($scheme // '') ? 443 : 80);
}

# An http or https URL's origin as HTTP::Tiny reads it: the host follows the
# first "@", and a host or port that reading leaves in doubt names none.
# (Any $url) -> Str|undef
sub url_origin {
  my ($url) = @_;
  return undef unless defined $url && !ref $url;
  my ($scheme, $host) = "$url" =~ m{\A([^:/?#]+)://([^/?#]*)} or return undef;
  $scheme = lc $scheme;
  return undef unless 'http' eq $scheme || 'https' eq $scheme;
  $host =~ s/\A[^@]*@//;
  my $port = $host =~ s/:(\d*)\z// && length $1 ? 0 + $1 : 'https' eq $scheme ? 443 : 80;
  return undef unless $port <= 65535
    && $host =~ /\A(?:[A-Za-z0-9._~-]+|\[[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*\])\z/;
  return $scheme . '://' . lc($host) . ':' . $port;
}

# The origins a link declares for itself; the model's bn.link.origins.
# (HashRef|undef $link) -> ArrayRef
sub link_origins {
  my ($link) = @_;
  my $origins = Voxgig::Struct::ismap($link) ? $link->{origins} : undef;
  return Voxgig::Struct::islist($origins) ? $origins : [];
}

# The API's origins: the client's base, a server the context's point
# declares, and an origin the link declares, compared by exact origin. A URL
# that does not parse, and a server still naming a variable, name none.
# (ProjectNameContext|undef $ctx, Any $url, HashRef|undef $link) -> Bool
sub api_origin {
  my ($ctx, $url, $link) = @_;
  my $origin = url_origin($url);
  return 0 unless defined $origin;
  my $point = Voxgig::Struct::ismap($ctx) ? $ctx->{point} : undef;
  my $servers = Voxgig::Struct::ismap($point) ? $point->{servers} : undef;
  for my $declared (ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{base}),
    (map { Voxgig::Struct::ismap($_) ? $_->{url} : undef }
      (Voxgig::Struct::islist($servers) ? @$servers : ())),
    @{ link_origins($link) }) {
    next unless defined $declared && !ref $declared && $declared !~ /[{}]/;
    my $one = url_origin($declared);
    return 1 if defined $one && $one eq $origin;
  }
  return 0;
}

# A bare request is a fetch definition whose "bare" key holds its headers as
# the transport sends them. No wrapper adds to it, signs it or answers its
# refusal with a credential; the base transport refuses it unless its
# headers still read the same, and sends that record.
# (HashRef $fetchdef) -> HashRef
sub mark_bare {
  my ($fetchdef) = @_;
  my $record = _header_record($fetchdef->{headers}) // {};
  Hash::Util::lock_hash(%$record);
  $fetchdef->{bare} = $record;
  return $fetchdef;
}

# (Any $fetchdef) -> Bool
sub is_bare {
  my ($fetchdef) = @_;
  return Voxgig::Struct::ismap($fetchdef) && Voxgig::Struct::ismap($fetchdef->{bare}) ? 1 : 0;
}

# The transport sends each defined value that is not a reference, under its
# name lower-cased; a name spelled twice is read joined, in sorted order.
# (Any $headers) -> HashRef|undef
sub _header_record {
  my ($headers) = @_;
  return {} unless $headers;
  return undef unless Voxgig::Struct::ismap($headers);
  my %out;
  my $read = eval {
    for my $name (sort keys %$headers) {
      my $value = $headers->{$name};
      next unless defined $value && !ref $value;
      my $key = lc $name;
      $out{$key} = exists $out{$key} ? "$out{$key}, $value" : "$value";
    }
    1;
  };
  return $read ? \%out : undef;
}

# (ProjectNameContext $ctx, HashRef $fetchdef) -> ProjectNameError|undef
sub bare_refusal {
  my ($ctx, $fetchdef) = @_;
  my $built = $fetchdef->{bare};
  my $now = _header_record($fetchdef->{headers});
  return $ctx->make_error('binary_link_refused',
    'a request to another origin carries headers that cannot be read')
    unless defined $now;
  my %names = map { ($_ => 1) } keys %$built, keys %$now;
  my @changed = sort grep {
    !(exists $built->{$_} && exists $now->{$_} && $built->{$_} eq $now->{$_})
  } keys %names;
  return undef unless @changed;
  return $ctx->make_error('binary_link_refused',
    'a request to another origin had its headers changed after it was built: ' . join(', ', @changed));
}

1;
