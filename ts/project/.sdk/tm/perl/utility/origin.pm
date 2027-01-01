# ProjectName SDK utility: origin

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Tie::Hash ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/option.pm"));
require(Cwd::abs_path("$__dir/plain.pm"));
require(Cwd::abs_path("$__dir/fetcher.pm"));

# A bare request's record: it reads as a hash and refuses every change.
package ProjectNameBareRecord;
our @ISA = ('Tie::StdHash');
sub TIEHASH { my ($class, $data) = @_; return bless { %$data }, $class }
sub STORE { die "a bare request's record cannot be changed\n" }
sub DELETE { die "a bare request's record cannot be changed\n" }
sub CLEAR { die "a bare request's record cannot be changed\n" }

package ProjectNameUtilities;

my $SERVER_VARIABLE = qr/(\{([^{}]+)\})/;
# A variable that opens the URL stands for its origin, as apidef reads it.
my $ORIGIN_VARIABLE = qr{\A\{[^{}]+\}(?:\z|[/?#])};

# Scheme, host and port, as the redirect loops compare them.
# (Str $url) -> Str
sub origin_of {
  my ($url) = @_;
  my ($scheme, $host, $port) = lc($url // '') =~ m{\A([^:/?#]+)://(?:[^@/?#]*@)?(\[[^\]]*\]|[^:/?#]*)(?::(\d+))?};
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

sub _origin_text {
  my ($value) = @_;
  return defined $value && !ref $value ? "$value" : '';
}

sub _origin_own {
  my ($map, $name) = @_;
  return Voxgig::Struct::ismap($map) && exists $map->{$name} ? _origin_text($map->{$name}) : '';
}

# A point's server as the client reaches it: each variable at the caller's
# value by its name, else its default, else, in test mode, a stand-in.
# (ProjectNameContext|undef $ctx, HashRef $server) -> HashRef
sub server_url {
  my ($ctx, $server) = @_;
  my $derived = ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{server});
  my $given = Voxgig::Struct::ismap($derived) ? $derived->{variable} : undef;
  my $testmode = ProjectNameHelpers::is_true(
    ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{testmode}));
  $server = {} unless Voxgig::Struct::ismap($server);
  my @missing;
  my $declared = _origin_text($server->{template});
  $declared = _origin_text($server->{url}) if '' eq $declared;
  my $fill = sub {
    my ($whole, $name) = @_;
    my $value = _origin_own($given, $name);
    $value = _origin_own($server->{variables}, $name) if '' eq $value;
    return $value if '' ne $value;
    return "test-$name" if $testmode;
    push @missing, $name;
    return $whole;
  };
  (my $url = $declared) =~ s/$SERVER_VARIABLE/$fill->($1, $2)/ge;
  return { url => $url, missing => \@missing } if @missing;
  $url = "https://$url"
    if $declared =~ $ORIGIN_VARIABLE && $url !~ m{\A(?:[a-z][a-z0-9+.-]*:)?//}i && $url !~ m{\A/};
  my $base = _origin_text(ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{base}));
  if ('' ne $url && $url !~ /\A[a-z][a-z0-9+.-]*:/i && '' ne $base) {
    my $joined = resolve_location($base, $url);
    $url = $joined if defined $joined;
  }
  return { url => $url, missing => [] };
}

# The API's origins: the client's base, a server the point declares, an
# origin the link declares, and, without a base, a direct() call's URL. A
# server with a variable left names none.
# (ProjectNameContext|undef $ctx, Any $url, HashRef|undef $link) -> Bool
sub api_origin {
  my ($ctx, $url, $link) = @_;
  my $origin = url_origin($url);
  return 0 unless defined $origin;
  my $base = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{base});
  my $point = Voxgig::Struct::ismap($ctx) ? $ctx->{point} : undef;
  my $servers = Voxgig::Struct::ismap($point) ? $point->{servers} : undef;
  my @filled = map { $_->{url} } grep { !@{ $_->{missing} } }
    map { server_url($ctx, $_) } (Voxgig::Struct::islist($servers) ? @$servers : ());
  my $out = Voxgig::Struct::ismap($ctx) ? $ctx->{out} : undef;
  my $direct = '' eq _origin_text($base) && Voxgig::Struct::ismap($out) && Voxgig::Struct::ismap($out->{direct})
    ? $out->{direct}{path} : undef;
  for my $declared ($base, @filled, @{ link_origins($link) }, $direct) {
    next unless defined $declared && !ref $declared && $declared !~ /[{}]/;
    my $one = url_origin($declared);
    return 1 if defined $one && $one eq $origin;
  }
  return 0;
}

# The link whose URL a transfer is at: its definition's, else its call's.
# (ProjectNameContext|undef $ctx, Any $fetchdef) -> HashRef|undef
sub link_of {
  my ($ctx, $fetchdef) = @_;
  my $own = ref $fetchdef eq 'HASH' ? $fetchdef->{transfer} : undef;
  my $transfer = ref $own eq 'HASH' ? $own : call_transfer($ctx);
  return $transfer ? $transfer->{link} : undef;
}

# A bare request's "bare" key holds its URL, method and headers as built,
# and bare_request records the same on its call, so a wrapper that rebuilds
# the definition does not lose it. No wrapper signs it or adds to it, and it
# is refused unless all three still read as built.
# (Str $url, HashRef $fetchdef) -> HashRef
sub mark_bare {
  my ($url, $fetchdef) = @_;
  my $headers = _sealed(header_record($fetchdef->{headers}) // {});
  $fetchdef->{bare} = _sealed({ url => "$url", method => _bare_method($fetchdef), headers => $headers });
  return $fetchdef;
}

sub _sealed {
  my ($data) = @_;
  tie my %sealed, 'ProjectNameBareRecord', $data;
  return \%sealed;
}

# (Any $fetchdef) -> Bool
sub is_bare {
  my ($fetchdef) = @_;
  return Voxgig::Struct::ismap($fetchdef) && Voxgig::Struct::ismap($fetchdef->{bare}) ? 1 : 0;
}

# The client's own tls trust judges the API's origins, and where a request that
# is not bare began.
# (ProjectNameContext|undef $ctx, Str $url, Str $first, Any $fetchdef) -> Bool
sub trust_holds {
  my ($ctx, $url, $first, $fetchdef) = @_;
  return (!is_bare($fetchdef) && origin_of($first) eq origin_of($url))
    || api_origin($ctx, $url, link_of($ctx, $fetchdef)) ? 1 : 0;
}

# The record of a bare request: its definition's, else its call's latest for the
# URL, an ended one too: an attempt given up on can still come. One to neither
# such a URL nor one of the API's origins is bare with its URL changed.
# (ProjectNameContext|undef $ctx, Str $url, Any $fetchdef) -> HashRef|undef
sub bare_of {
  my ($ctx, $url, $fetchdef) = @_;
  return $fetchdef->{bare} if is_bare($fetchdef);
  my $out = Voxgig::Struct::ismap($ctx) && Voxgig::Struct::ismap($ctx->{out}) ? $ctx->{out} : {};
  my ($live, $ended) = @$out{qw(bare bared)};
  $_ = Voxgig::Struct::islist($_) ? $_ : [] for $live, $ended;
  my @calls = reverse @$ended, @$live;
  my ($same) = grep { defined $url && $url eq $_->{url} } @calls;
  return $same if defined $same || !@calls;
  my $ours = api_origin($ctx, $url, link_of($ctx, $fetchdef)) || (!@$live && !defined url_origin($url));
  return $ours ? undef : $calls[0];
}

sub _bare_method {
  my ($fetchdef) = @_;
  my $method = defined $fetchdef->{method} && !ref $fetchdef->{method} ? uc "$fetchdef->{method}" : '';
  return '' eq $method ? 'GET' : $method;
}

# The transport sends the text of each value given, under its name lower-cased;
# a name spelled twice is read joined, in sorted order.
# (Any $headers) -> HashRef|undef
sub header_record {
  my ($headers) = @_;
  return {} unless $headers;
  return undef unless Voxgig::Struct::ismap($headers);
  my %out;
  my $read = eval {
    for my $name (sort keys %$headers) {
      my $value = $headers->{$name};
      next unless ProjectNameHelpers::given($value);
      $value = header_text($name, $value);
      my $key = lc $name;
      $out{$key} = exists $out{$key} ? "$out{$key}, $value" : "$value";
    }
    1;
  };
  return $read ? \%out : undef;
}

# (ProjectNameContext $ctx, Str $url, HashRef $fetchdef, HashRef $built) -> ProjectNameError|undef
sub bare_refusal {
  my ($ctx, $url, $fetchdef, $built) = @_;
  my $changed = ($url // '') ne $built->{url} ? 'URL'
    : _bare_method($fetchdef) ne $built->{method} ? 'method' : undef;
  return $ctx->make_error('binary_link_refused',
    "a request to another origin had its $changed changed after it was built")
    if defined $changed;
  my $now = header_record($fetchdef->{headers});
  return $ctx->make_error('binary_link_refused',
    'a request to another origin carries headers that cannot be read')
    unless defined $now;
  my $was = $built->{headers};
  my %names = map { ($_ => 1) } keys %$was, keys %$now;
  my @changed = sort grep {
    !(exists $was->{$_} && exists $now->{$_} && $was->{$_} eq $now->{$_})
  } keys %names;
  return undef unless @changed;
  return $ctx->make_error('binary_link_refused',
    'a request to another origin had its headers changed after it was built: ' . join(', ', @changed));
}

# A bare request as sent, with its own headers and none of the platform's
# credentials, else refused; any other request as it is.
# (ProjectNameContext $ctx, Str $url, HashRef $fetchdef) -> (HashRef|undef, ProjectNameError|undef)
sub bare_checked {
  my ($ctx, $url, $fetchdef) = @_;
  my $bare = bare_of($ctx, $url, $fetchdef);
  return ($fetchdef, undef) unless defined $bare;
  my $refused = bare_refusal($ctx, $url, $fetchdef, $bare);
  return (undef, $refused) if defined $refused;
  return ({ %$fetchdef, headers => { %{ $bare->{headers} } }, credentials => 'omit', bare => $bare }, undef);
}

# The check in front of the transport the client installed: its own, the
# test feature's mock or a caller's fetcher.
# (CodeRef $inner) -> CodeRef
sub bare_guard {
  my ($inner) = @_;
  return sub {
    my ($ctx, $url, $fetchdef) = @_;
    my ($checked, $refused) = bare_checked($ctx, $url, $fetchdef);
    return defined $checked ? $inner->($ctx, $url, $checked) : (undef, $refused);
  };
}

1;
