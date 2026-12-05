# ProjectName SDK utility: fetcher

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use HTTP::Tiny ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../core/error.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# One HTTP::Tiny per (proxy, redirect) setting: a client keeps its
# connection alive between requests, so one per request reused nothing.
my %HTTP_CLIENTS;

sub _http_client {
  my (%new_args) = @_;
  my $key = join "\n", map { "$_=$new_args{$_}" } sort keys %new_args;
  return $HTTP_CLIENTS{$key} //= HTTP::Tiny->new(%new_args);
}

our $GETONLY_ENV = 'VOXGIG_GETONLY_GUARD';

# A GET-only live run refuses any other method before it is sent. The error
# names the path alone: the query can carry a credential.
# (Str $fullurl, Str $method) -> ProjectNameError|undef
sub getonly_refusal {
  my ($fullurl, $method) = @_;
  return undef if ($ENV{$GETONLY_ENV} // '') ne 'TRUE' || 'GET' eq $method;
  my $rest = "$fullurl";
  $rest =~ s{\A[^:/?#]*://[^/?#]*}{};
  my ($path) = $rest =~ m{\A([^?#]*)};
  $path = '/' if '' eq $path;
  return ProjectNameError->new('fetch_getonly_block',
    "[GET-ONLY GUARD] blocked $method $path");
}

our @REDIRECT_STATUS = (301, 302, 303, 307, 308);
our $REDIRECT_MAX = 5;

# The Location resolved against the URL that answered with it (RFC 3986 5.2).
# (Str $base, Str $loc) -> Str|undef
sub resolve_location {
  my ($base, $loc) = @_;
  $loc =~ s/\s+//g;
  $loc =~ s/#.*//s;
  return $loc if $loc =~ m{\A[A-Za-z][A-Za-z0-9+.-]*:};
  my ($scheme, $auth, $path, $query) = $base =~ m{\A([^:/?#]+):(?://([^/?#]*))?([^?#]*)(\?[^#]*)?};
  return undef unless defined $scheme;
  return "$scheme:$loc" if $loc =~ m{\A//};
  $path = '/' if '' eq $path;
  my ($lpath, $lquery) = $loc =~ m{\A([^?]*)(\?.*)?\z}s;
  if ('' eq $lpath) {
    $lpath = $path;
    $lquery = $query unless defined $lquery;
  }
  elsif ($lpath !~ m{\A/}) {
    (my $dir = $path) =~ s{[^/]*\z}{};
    $lpath = $dir . $lpath;
  }
  my @out;
  for my $seg (split m{/}, $lpath, -1) {
    if ('..' eq $seg) { pop @out if 1 < @out; }
    elsif ('.' ne $seg) { push @out, $seg; }
  }
  push @out, '' if $lpath =~ m{(?:\A|/)\.\.?\z};
  return "$scheme://" . ($auth // '') . join('/', @out) . ($lquery // '');
}

sub _origin {
  my ($url) = @_;
  my ($scheme, $host, $port) = lc($url) =~ m{\A([^:/?#]+)://(?:[^@/?#]*@)?(\[[^\]]*\]|[^:/?#]*)(?::(\d+))?};
  return join ':', $scheme // '', $host // '', $port // ('https' eq ($scheme // '') ? 443 : 80);
}

# What another origin is not sent: the names every client drops, and
# whatever the SDK holds as a secret, by its name or by its value. A call
# with no context is answered from the schema's sensitive names.
sub _is_credential {
  my ($ctx, $name, $value) = @_;
  return 1 if lc($name) =~ /\A(?:authorization|cookie|proxy-authorization)\z/;
  my $utility = Voxgig::Struct::ismap($ctx) ? $ctx->{utility} : undef;
  my $secret = (Voxgig::Struct::ismap($utility) && $utility->{clean_secret}) || $REGISTRY{clean_secret};
  return ref $secret eq 'CODE' && $secret->($ctx, $name, $value) ? 1 : 0;
}

# HTTP::Tiny cannot resolve a relative-path Location, so it follows none here.
# A GET or HEAD follows a redirect, unless the fetch definition says "manual",
# each hop passing the GET-only guard first; past $REDIRECT_MAX hops, or where
# a body would go to another origin, the 3xx is the answer. Another origin is
# not sent the request's credentials.
# The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
# the authority. Empty is unset; undef for neither.
sub _tls_trust {
  my ($ctx) = @_;
  my $options = $ctx ? $ctx->{client}->options_map : {};
  my ($fp, $ca) = map {
    my $v = ProjectNameHelpers::gpath($options, $_);
    $v = defined $v && !ref $v ? "$v" : '';
    $v =~ s/\A\s+|\s+\z//g;
    $v
  } ('tls.fingerprint', 'tls.ca');
  return (undef, undef) if '' eq $fp && '' eq $ca;
  my $pin = lc $fp;
  $pin =~ s/\Asha256://;
  $pin =~ s/://g;
  return (undef, 'tls.fingerprint is not a SHA-256 fingerprint of 64 hex digits')
    if '' ne $fp && $pin !~ /\A[0-9a-f]{64}\z/;
  return ({ pin => ('' eq $fp ? undef : $pin), ca => $ca }, undef);
}

# Verification is replaced, never dropped: under a pin the certificate
# presented must be the pinned one, which stands in for the trust store,
# and IO::Socket::SSL still checks its dates and its name; a ca is the only
# authority. One option set per trust, so the client it keys is reused.
my %TLS_OPTIONS;
my %TLS_FILES;
my %CHAIN_UNTRUSTED = map { $_ => 1 } (2, 18, 19, 20, 21, 27);

sub _tls_options {
  my ($trust) = @_;
  my $key = join "\n", $trust->{pin} // '', $trust->{ca};
  return $TLS_OPTIONS{$key} //= do {
    require File::Temp;
    require Net::SSLeay;
    my %ssl;
    if ('' ne $trust->{ca}) {
      my $file = File::Temp->new(TEMPLATE => 'sdktlsXXXXXX', TMPDIR => 1, UNLINK => 1);
      print {$file} $trust->{ca};
      close $file;
      $ssl{SSL_ca_file} = "$file";
      $TLS_FILES{$key} = $file;
    }
    if (defined(my $pin = $trust->{pin})) {
      my $open = '' eq $trust->{ca};
      $ssl{SSL_verify_callback} = sub {
        my ($ok, $store, undef, undef, $cert, $depth) = @_;
        my $chained = $ok || ($open && $CHAIN_UNTRUSTED{Net::SSLeay::X509_STORE_CTX_get_error($store)});
        return $chained ? 1 : 0 if $depth > 0;
        my $seen = lc(Net::SSLeay::X509_get_fingerprint($cert, 'sha256') // '');
        $seen =~ s/://g;
        return $chained && $seen eq $pin ? 1 : 0;
      };
    }
    \%ssl;
  };
}

our $DefaultHttpFetch = sub {
  my ($fullurl, $fetchdef, $ctx) = @_;
  $fetchdef = {} unless defined $fetchdef;
  my ($trust, $untrusted) = _tls_trust($ctx);
  return (undef, $untrusted) if defined $untrusted;

  my $method = uc(defined $fetchdef->{method} ? "$fetchdef->{method}" : 'GET');
  my $follow = ($method eq 'GET' || $method eq 'HEAD')
    && !(defined $fetchdef->{redirect} && !ref $fetchdef->{redirect} && 'manual' eq $fetchdef->{redirect});
  my $client = ref $ctx ? $ctx->{client} : undef;
  my $signer = ref $client && ref $client->{_signer} eq 'CODE' ? $client->{_signer} : undef;
  my $resign = 0;
  my $url = $fullurl;
  for (my $hops = 0; ; $hops++) {
    my $refused = getonly_refusal($url, $method);
    return (undef, $refused) if $refused;
    # A signature covers one request, so a same-origin hop is signed afresh;
    # a cross-origin hop has already lost it with the credentials.
    if ($resign) {
      ($fetchdef, $refused) = $signer->($ctx, $url, $fetchdef);
      return (undef, $refused) if defined $refused;
    }
    my ($res, $err) = _send_once($url, $fetchdef, $method, $trust);
    my $location = $res ? $res->{headers}{location} : undef;
    my $next = $follow && defined $location && !ref $location && $hops < $REDIRECT_MAX
      && (grep { $_ == $res->{status} } @REDIRECT_STATUS) ? resolve_location($url, $location) : undef;
    return ($res, $err) unless defined $next;
    my $crosses = _origin($next) ne _origin($url);
    if ($crosses) {
      return ($res, $err) if defined $fetchdef->{body};
      my $headers = Voxgig::Struct::ismap($fetchdef->{headers}) ? $fetchdef->{headers} : {};
      $fetchdef = { %$fetchdef, headers => { map { $_ => $headers->{$_} }
        grep { !_is_credential($ctx, $_, $headers->{$_}) } keys %$headers } };
    }
    $resign = !$crosses && defined $signer;
    $url = $next;
  }
};

sub _send_once {
  my ($fullurl, $fetchdef, $method, $trust) = @_;
  my $body = $fetchdef->{body};
  my $headers = Voxgig::Struct::ismap($fetchdef->{headers}) ? $fetchdef->{headers} : {};

  my %hdrs;
  my $has_ua = 0;
  for my $k (keys %$headers) {
    my $v = $headers->{$k};
    next unless defined $v && !ref $v;
    $has_ua = 1 if lc("$k") eq 'user-agent';
    $hdrs{$k} = "$v";
  }
  # Default User-Agent - some CDNs block library defaults. Use the project's
  # agent (main.kit.http.useragent, browser-shaped by default) unless the
  # caller already set one, and record it with the headers the request sent.
  unless ($has_ua) {
    $hdrs{'User-Agent'} = 'PROJECTUSERAGENT';
    $headers->{'user-agent'} = $hdrs{'User-Agent'};
  }

  # HTTP::Tiny sends bytes: a character string goes out as UTF-8, and a
  # filehandle is read.
  if (ref $body eq 'GLOB' || (Scalar::Util::blessed($body) && $body->can('read'))) {
    local $/;
    my $fh = $body;
    $body = <$fh>;
  }
  my $opts = { headers => \%hdrs };
  if (defined $body && !ref $body) {
    my $content = "$body";
    utf8::encode($content) if utf8::is_utf8($content);
    $opts->{content} = $content;
  }

  my %new_args = (max_redirect => 0);
  # Both keys: HTTP::Tiny lets the environment override its generic proxy.
  $new_args{http_proxy} = $new_args{https_proxy} = "$fetchdef->{proxy}"
    if defined $fetchdef->{proxy} && !ref $fetchdef->{proxy}
      && length $fetchdef->{proxy};
  # A bound in milliseconds, for a caller beneath the timeout feature.
  $new_args{timeout} = $fetchdef->{timeout} / 1000
    if defined $fetchdef->{timeout} && !ref $fetchdef->{timeout}
      && $fetchdef->{timeout} =~ /\A\d+(?:\.\d+)?\z/ && $fetchdef->{timeout} > 0;

  if ($trust) {
    $new_args{verify_SSL} = 1;
    $new_args{SSL_options} = _tls_options($trust);
  }

  # A request that got no answer fails the operation.
  my $res = eval { _http_client(%new_args)->request($method, $fullurl, $opts) };
  if (!$res) {
    my $e = (defined $@ && length $@) ? "$@" : 'request failed';
    $e =~ s/\s+\z//;
    return (undef, $e);
  }

  # HTTP::Tiny reports a network failure (DNS, TCP, TLS, a timeout) as a
  # synthesized 599 carrying the error text.
  if (599 == ($res->{status} || 0) && !$res->{success}) {
    my $reason = (defined $res->{content} && length $res->{content})
      ? "$res->{content}" : 'network error';
    $reason =~ s/\s+\z//;
    return (undef, $reason);
  }

  my $resp_headers = {};
  my $rh = $res->{headers} || {};
  for my $k (keys %$rh) {
    my $v = $rh->{$k};
    $v = join(', ', @$v) if ref $v eq 'ARRAY';
    $resp_headers->{lc "$k"} = $v;
  }

  my $content = $res->{content};
  my $encoding = lc(defined $resp_headers->{'content-encoding'} ? $resp_headers->{'content-encoding'} : '');
  $encoding =~ s/\A\s+|\s+\z//g;
  if (defined $content && length $content && $encoding =~ /\A(?:gzip|x-gzip|deflate)\z/) {
    my ($decoded, $derr) = _decode_body($content, $encoding);
    return (undef, $derr) if defined $derr;
    $content = $decoded;
  }

  my $json_body;
  my $unreadable = 0;
  if (defined $content && $content =~ /\S/) {
    my $parsed = eval { $json_body = Voxgig::Struct::parse_json($content); 1 };
    $unreadable = 1 unless $parsed;
  }
  my $captured = $json_body;

  return ({
    'status' => int($res->{status} || 0),
    'statusText' => (defined $res->{reason} ? "$res->{reason}" : ''),
    'headers' => $resp_headers,
    'json' => sub { $captured },
    'body' => $content,
    'unreadable' => $unreadable,
  }, undef);
}

# HTTP::Tiny decodes no Content-Encoding, and a server may compress its answer
# whatever the request asked for. Deflate is zlib-wrapped, or
# raw as some servers send it.
sub _decode_body {
  no warnings 'once';
  my ($content, $encoding) = @_;
  my $out;
  my $ok = eval {
    if ('deflate' eq $encoding) {
      require IO::Uncompress::Inflate;
      require IO::Uncompress::RawInflate;
      IO::Uncompress::Inflate::inflate(\$content => \$out, Transparent => 0)
        or IO::Uncompress::RawInflate::rawinflate(\$content => \$out, Transparent => 0)
        or die "$IO::Uncompress::RawInflate::RawInflateError\n";
    }
    else {
      require IO::Uncompress::Gunzip;
      IO::Uncompress::Gunzip::gunzip(\$content => \$out, Transparent => 0)
        or die "$IO::Uncompress::Gunzip::GunzipError\n";
    }
    1;
  };
  if (!$ok) {
    my $e = "$@";
    $e =~ s/\s+\z//;
    return (undef, "response body is not valid $encoding data: $e");
  }
  return ($out, undef);
}

# (ProjectNameContext $ctx, Str $fullurl, HashRef $fetchdef) -> (HashRef|undef, ProjectNameError|undef)
$REGISTRY{fetcher} = sub {
  my ($ctx, $fullurl, $fetchdef) = @_;

  my $mode = $ctx->{client}{mode};
  $mode = '' unless defined $mode;
  if ('live' ne $mode) {
    return (undef, $ctx->make_error('fetch_mode_block',
      "Request blocked by mode: \"$mode\" (URL was: \"$fullurl\")"));
  }

  my $options = $ctx->{client}->options_map;
  if (ProjectNameHelpers::is_true(ProjectNameHelpers::gpath($options, 'feature.test.active'))) {
    return (undef, $ctx->make_error('fetch_test_block',
      "Request blocked as test feature is active (URL was: \"$fullurl\")"));
  }

  my $sys_fetch = ProjectNameHelpers::gpath($options, 'system.fetch');

  return $DefaultHttpFetch->($fullurl, $fetchdef, $ctx) if !defined $sys_fetch;
  return $sys_fetch->($fullurl, $fetchdef) if ref $sys_fetch eq 'CODE';

  return (undef, $ctx->make_error('fetch_invalid', 'system.fetch is not a valid function'));
};

1;
