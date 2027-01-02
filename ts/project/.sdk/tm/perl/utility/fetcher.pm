# ProjectName SDK utility: fetcher

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use HTTP::Tiny ();
use Scalar::Util ();
use Time::HiRes ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../core/error.pm"));
require(Cwd::abs_path("$__dir/transfer.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/option.pm"));
require(Cwd::abs_path("$__dir/origin.pm"));
require(Cwd::abs_path("$__dir/plain.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# One HTTP::Tiny per (proxy, redirect) setting: a client keeps its
# connection alive between requests, so one per request reused nothing.
my %HTTP_CLIENTS;

sub _http_client {
  my (%new_args) = @_;
  my $key = join "\n", map { "$_=$new_args{$_}" } sort keys %new_args;
  return $HTTP_CLIENTS{$key} //= ProjectNameHTTP->new(%new_args);
}

# HTTP::Tiny reads a body whole, or gives a callback 32 KB at a time once they
# are in. An answer that is text is read here as it arrives, to its bound.
{
  package ProjectNameHTTP;
  our @ISA = ('HTTP::Tiny');

  sub _open_handle {
    my $self = shift;
    my $handle = do {
      local $self->{timeout} = ProjectNameHTTPHandle::_until($self->{timeout});
      $self->SUPER::_open_handle(@_);
    };
    # A connection outlives the request that opened it.
    $handle->{timeout} = $self->{timeout};
    return bless $handle, 'ProjectNameHTTPHandle';
  }

  # A bare request carries the headers it states, and none that HTTP::Tiny adds
  # of its own: a signature may cover each one that is sent. HTTP::Tiny dies of a
  # stated host: each request goes under that of its URL.
  sub _prepare_headers_and_cb {
    my ($self, $request, $args, @more) = @_;
    my %stated = %{ $args->{headers} || {} };
    delete @stated{ grep { 'host' eq lc } keys %stated };
    $args = { %$args, headers => \%stated };
    my $done = $self->SUPER::_prepare_headers_and_cb($request, $args, @more);
    $request->{cb} = _told(\$args->{content}, $ProjectNameHTTPHandle::MOVED)
      if $request->{cb} && !ref $args->{content} && $ProjectNameHTTPHandle::MOVED;
    return $done unless $ProjectNameHTTPHandle::BARE;
    delete @{ $request->{headers} }{qw(user-agent content-type)};
    $request->{headers}{lc $_} = $args->{headers}{$_} for keys %{ $args->{headers} || {} };
    return $done;
  }

  # A transfer's body held in memory, in pieces: its clock is told of each.
  sub _told {
    my ($content, $moved) = @_;
    my $at = 0;
    return sub {
      $moved->();
      my $piece = $at < length $$content ? substr($$content, $at, $ProjectNameUtilities::PIECE) : '';
      $at += length $piece;
      return $piece;
    };
  }

  # HTTP::Tiny tries once more by itself where a connection broke, as the start
  # of its error says. A body already asked for is part read, and a request that
  # was answered has arrived: either goes once.
  sub _request {
    my ($self, $method, $url, $args) = @_;
    my $body = $args->{content};
    local $ProjectNameHTTPHandle::ONCE;
    local $args->{content} = sub { $ProjectNameHTTPHandle::ONCE = 1; return $body->(@_) }
      if ref $body eq 'CODE';
    my $response;
    return $response if eval { $response = $self->SUPER::_request($method, $url, $args); 1 };
    my $err = $@;
    die ref $err || !$ProjectNameHTTPHandle::ONCE ? $err : "The connection failed: $err";
  }

  package ProjectNameHTTPHandle;
  our @ISA = ('HTTP::Tiny::Handle');
  # The rule of the request that runs: the most bytes to read of an answer.
  our $MOST;
  # Whether the request that runs is bare.
  our $BARE;
  # What to call as each piece of the request that runs goes.
  our $MOVED;
  # Whether the request that runs is not to go again by itself.
  our $ONCE;
  # The deadline of the request that runs, an instant of Time::HiRes::time().
  our $UNTIL;
  # A wait lasts this much longer than what is left of the deadline, so that
  # the clock has passed it by then: a wait of Windows can end 16 ms early.
  our $STEP = 0.016;

  # The seconds to wait: `$most` of them, or fewer where the deadline is nearer.
  sub _until {
    my ($most) = @_;
    return $most unless defined $UNTIL;
    my $left = $UNTIL - Time::HiRes::time();
    $left = ($left < 0 ? 0 : $left) + $STEP;
    return defined $most && $most < $left ? $most : $left;
  }

  sub _do_timeout {
    my ($self, $type, $timeout) = @_;
    if (defined $UNTIL) {
      return 0 if $UNTIL < Time::HiRes::time();
      $timeout = _until(defined $timeout && 0 <= $timeout ? $timeout : undef);
    }
    return $self->SUPER::_do_timeout($type, $timeout);
  }

  # A server can answer and close before it has read all of a request, as where it
  # refuses a file: why the sending ended is kept, and stands where no answer comes.
  sub write {
    my $self = shift;
    my $sent = eval { $self->SUPER::write(@_) };
    return $sent if defined $sent;
    $self->{broke} = $@ if $@ =~ /\A(?:Socket closed|Could not write)/;
    die $@;
  }

  sub write_request {
    my ($self, $request) = @_;
    delete $self->{broke};
    eval { $self->SUPER::write_request($request); 1 } or defined $self->{broke} or die $@;
    return;
  }

  sub read_response_header {
    my ($self) = @_;
    return $self->SUPER::read_response_header unless defined $self->{broke};
    my $response = eval { $self->SUPER::read_response_header } or die $self->{broke};
    $ONCE = 1;
    $response->{headers}{connection} = 'close';
    return $response;
  }

  # Answers whether the connection stands at the body's end, and can be kept.
  sub read_body {
    my ($self, $callback, $response) = @_;
    my $headers = ProjectNameUtilities::_joined_headers($response->{headers});
    my $most = $MOST ? $MOST->($response->{status}, $headers) : undef;
    return $self->SUPER::read_body($callback, $response) unless defined $most;
    $response->{most} = $most;
    ($response->{content}, my $ended) = ProjectNameUtilities::_body_start($self, $headers, $most);
    return $ended;
  }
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
my @FILE_REDIRECT = (301, 302, 307, 308);

# How often a stalled read of a download looks at the call's signal.
my $POLL = 0.1;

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

# The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
# the authority. Empty is unset; undef for neither.
sub _tls_trust {
  my ($ctx) = @_;
  my ($fp, $ca) = map {
    my $v = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{$_});
    $v = defined $v && !ref $v ? "$v" : '';
    $v =~ s/\A\s+|\s+\z//g;
    $v
  } ('tls.fingerprint', 'tls.ca');
  return (undef, undef) if '' eq $fp && '' eq $ca;
  my $pin = lc $fp;
  $pin =~ s/\Asha256://;
  $pin =~ s/://g;
  return (undef, $ProjectNameOption::OPTION{'tls.fingerprint'}{path}
    . ' is not a SHA-256 fingerprint of 64 hex digits')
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

# (ProjectNameContext $ctx) -> Bool
sub carries_file {
  my ($ctx) = @_;
  return ref $ctx && ref $ctx->{sources} eq 'HASH' && %{ $ctx->{sources} } ? 1 : 0;
}

# Whether a request's body is a file, its operation's or one written by a link.
# (ProjectNameContext $ctx, HashRef $fetchdef) -> Bool
sub sends_file {
  my ($ctx, $fetchdef) = @_;
  return 1 if carries_file($ctx);
  my $transfer = transfer_of($ctx, $fetchdef);
  return defined $fetchdef->{body} && $transfer && 'write' eq ($transfer->{direction} // '') ? 1 : 0;
}

# A transfer, or a request whose body was built from a binary source.
# (ProjectNameContext $ctx, HashRef $fetchdef) -> Bool
sub governed {
  my ($ctx, $fetchdef) = @_;
  return defined transfer_of($ctx, $fetchdef) || carries_file($ctx) ? 1 : 0;
}

# The client's hop signer, where a signing feature installed one.
sub _signer {
  my ($ctx) = @_;
  my $client = ref $ctx ? $ctx->{client} : undef;
  return ref $client && ref $client->{_signer} eq 'CODE' ? $client->{_signer} : undef;
}

# HTTP::Tiny cannot resolve a relative-path Location, so it follows none here.
# A GET or HEAD follows a redirect, unless the fetch definition says "manual",
# each hop passing the GET-only guard first; past $REDIRECT_MAX hops, or where
# a body would go to another origin, the 3xx is the answer. Another origin is
# not sent the request's credentials unless both are the API's own. A
# governed request always says "manual": follow_redirects decides its hops,
# around whatever fetch is used. `$first` is where its chain began.
our $DefaultHttpFetch = sub {
  my ($fullurl, $fetchdef, $ctx, $first) = @_;
  $fetchdef = {} unless defined $fetchdef;
  if (ref $fetchdef->{body}) {
    my ($body, $refused) = sent_body($fetchdef->{body});
    return (undef, ProjectNameError->new('request_body_encode', $refused, $ctx)) if defined $refused;
    $fetchdef = { %$fetchdef, body => $body };
  }
  my ($trust, $untrusted) = _tls_trust($ctx);
  return (undef, $ctx->make_error('fetch_tls', $untrusted)) if defined $untrusted;

  my $method = uc(defined $fetchdef->{method} ? "$fetchdef->{method}" : 'GET');
  my $manual = defined $fetchdef->{redirect} && !ref $fetchdef->{redirect}
    && 'manual' eq $fetchdef->{redirect};
  my $follow = ($method eq 'GET' || $method eq 'HEAD') && !$manual;
  my $signer = is_bare($fetchdef) ? undef : _signer($ctx);
  my $resign = 0;
  my $left = 0;
  my $url = $fullurl;
  for (my $hops = 0; ; $hops++) {
    my $refused = getonly_refusal($url, $method);
    return (undef, $refused) if $refused;
    # A signature covers one request, so a hop is signed afresh while the
    # chain stays on the API's origins; once it has left them, no hop is
    # signed, and a bare request never is.
    if ($resign) {
      ($fetchdef, $refused) = $signer->($ctx, $url, $fetchdef);
      return (undef, $refused) if defined $refused;
    }
    my $held = $trust && trust_holds($ctx, $url, $first // $fullurl, $fetchdef) ? $trust : undef;
    my ($res, $err) = _send_once($url, $fetchdef, $method, $held,
      $ctx ? sub { text_bound($ctx, @_) } : undef);
    # Each answer names the URL that gave it, which the cost feature checks
    # before it reads a price.
    $res->{url} = $url if ref $res eq 'HASH';
    my $location = $res ? $res->{headers}{location} : undef;
    my $next = $follow && defined $location && !ref $location && $hops < $REDIRECT_MAX
      && (grep { $_ == $res->{status} } @REDIRECT_STATUS) ? resolve_location($url, $location) : undef;
    return ($res, $err) unless defined $next;
    my $crosses = origin_of($next) ne origin_of($url);
    return ($res, $err) if $crosses && defined $fetchdef->{body};
    # A credential crosses origins only between two of the API's own.
    my $leaves = $crosses && !(api_origin($ctx, $url) && api_origin($ctx, $next));
    if ($leaves) {
      my $headers = Voxgig::Struct::ismap($fetchdef->{headers}) ? $fetchdef->{headers} : {};
      $fetchdef = { %$fetchdef, headers => { map { $_ => $headers->{$_} }
        grep { !_is_credential($ctx, $_, $headers->{$_}) } keys %$headers } };
    }
    cancel_body($res);
    $left ||= $leaves;
    $resign = !$left && defined $signer;
    $url = $next;
  }
};

# The hop rule of a governed request, around any fetch: the transport is
# asked not to follow, and a redirect it followed anyway is refused. A
# request that carries a file never resolves on a redirect it leaves.
# (ProjectNameContext $ctx, CodeRef $fetch, Str $fullurl, HashRef $fetchdef) -> (HashRef|undef, Any)
sub follow_redirects {
  my ($ctx, $fetch, $fullurl, $fetchdef) = @_;
  my $url = $fullurl;
  my $def = { %$fetchdef, redirect => 'manual' };
  my $link = link_of($ctx, $fetchdef);
  my $left = 0;
  for (my $hops = 0; ; $hops++) {
    my ($res, $err) = $fetch->($url, $def);
    return ($res, $err) if defined $err || ref $res ne 'HASH';
    my $status = $res->{status} // 0;
    my $unfollowed = sub {
      cancel_body($res);
      return (undef, redirect_refused($ctx, $status, $_[0]));
    };

    return $unfollowed->('the transport followed a redirect itself')
      if $res->{redirected} || (defined $res->{url} && !ref $res->{url} && '' ne $res->{url}
        && origin_of("$res->{url}") ne origin_of($url));

    my $filed = !defined transfer_of($ctx, $def) && carries_file($ctx)
      && (grep { $_ == $status } @FILE_REDIRECT) ? 1 : 0;
    my $location = header_value($res->{headers}, 'location');
    if ('' eq $location || !(grep { $_ == $status } @REDIRECT_STATUS) || $REDIRECT_MAX <= $hops) {
      return ($res, undef) unless $filed;
      return $unfollowed->('' eq $location ? 'it names no location' : 'it is past the redirect limit');
    }
    my $next = resolve_location($url, $location);
    my $to = defined $next ? parse_url($next) : undef;
    unless ($to) {
      return ($res, undef) unless $filed;
      return $unfollowed->('its location is not a URL');
    }

    # As a browser does: a 303, or a 301 or 302 to a POST, becomes a GET.
    my $method = uc($def->{method} // 'GET');
    my $toget = 303 == $status ? ('HEAD' ne $method && 'GET' ne $method)
      : ('POST' eq $method && 307 != $status && 308 != $status);
    my $cross = origin_of($next) ne origin_of($url);
    # A credential crosses origins only between two of the API's own.
    my $leaves = $cross && !(api_origin($ctx, $url, $link) && api_origin($ctx, $next, $link));
    my $body = $toget ? undef : $def->{body};

    return $unfollowed->('it would send the request again without its file')
      if $toget && 303 != $status && sends_file($ctx, $def);

    # A file transfer, or a body that carries a file, decides each hop for itself.
    my $transfer = transfer_of($ctx, $def)
      // (defined $body && carries_file($ctx) ? { direction => 'write' } : undef);
    if ($transfer) {
      register_capability($ctx, $next) if $cross;
      my ($resent, $spent) = defined $body ? resend_body($def) : (undef, 0);
      my $why = hop_refusal($ctx, $transfer, $def, $url, $next)
        // ($spent ? 'its body, a stream, cannot be sent again' : undef);
      return $unfollowed->($why) if defined $why;
      $body = $resent;
    }
    elsif (defined $body && ($cross || is_stream_body($body))) {
      return ($res, undef);
    }

    my $headers = Voxgig::Struct::ismap($def->{headers}) ? $def->{headers} : {};
    my %kept = map { $_ => $headers->{$_} } grep {
      !($toget && /\Acontent-/i) && !($leaves && _is_credential($ctx, $_, $headers->{$_}))
    } keys %$headers;
    my $nextdef = { %$def, method => ($toget ? 'GET' : $method), headers => \%kept };
    if (defined $body) {
      $nextdef->{body} = $body;
    }
    else {
      delete $nextdef->{body};
    }

    my $refused = getonly_refusal($next, $nextdef->{method});
    return (undef, $refused) if $refused;

    # As in $DefaultHttpFetch: a hop is signed afresh while the chain stays
    # on the API's origins, and a bare request never is.
    $left ||= $leaves;
    my $signer = is_bare($def) ? undef : _signer($ctx);
    if (!$left && $signer) {
      ($nextdef, $refused) = $signer->($ctx, $next, $nextdef);
      if (defined $refused) {
        cancel_body($res);
        return (undef, $refused);
      }
    }

    cancel_body($res);
    $url = $next;
    $def = $nextdef;
  }
}

# `$most` gives the most bytes to read of an answer that is text.
sub _send_once {
  my ($fullurl, $fetchdef, $method, $trust, $most) = @_;
  my $body = $fetchdef->{body};
  my $headers = Voxgig::Struct::ismap($fetchdef->{headers}) ? $fetchdef->{headers} : {};

  my %hdrs;
  my $has_ua = 0;
  for my $k (keys %$headers) {
    my $v = $headers->{$k};
    next unless ProjectNameHelpers::given($v);
    $has_ua = 1 if lc("$k") eq 'user-agent';
    $hdrs{$k} = header_text($k, $v);
  }
  # Default User-Agent - some CDNs block library defaults. Use the project's
  # agent (main.kit.http.useragent, browser-shaped by default) unless the
  # caller already set one, and record it with the headers the request sent.
  unless ($has_ua || is_bare($fetchdef)) {
    $hdrs{'User-Agent'} = 'PROJECTUSERAGENT';
    $headers->{'user-agent'} = $hdrs{'User-Agent'};
  }

  # HTTP::Tiny sends bytes: a character string goes out as UTF-8, and a
  # filehandle is read.
  if (is_stream_value($body)) {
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
  # The transport contract's request reader: HTTP::Tiny reads it as it sends.
  elsif (ref $body eq 'CODE') {
    my $signal = $fetchdef->{signal};
    $opts->{content} = sub {
      die "request aborted\n" if ProjectNameHelpers::cancelled($signal);
      return $body->();
    };
  }
  # HTTP::Tiny states the length of a POST or a PUT without a body alone.
  elsif (!defined $body && 'PATCH' eq uc $method) {
    $hdrs{'Content-Length'} = 0;
  }

  # Stated, as HTTP::Tiny before 0.083 verifies no certificate unasked.
  my %new_args = (max_redirect => 0, verify_SSL => 1);
  # Both keys, and no host left out: HTTP::Tiny lets the environment override its
  # generic proxy, and name hosts that a request asked by this one would pass by.
  @new_args{qw(http_proxy https_proxy no_proxy)} = (("$fetchdef->{proxy}") x 2, '')
    if defined $fetchdef->{proxy} && !ref $fetchdef->{proxy}
      && length $fetchdef->{proxy};
  # A bound in milliseconds, for a caller beneath the timeout feature.
  $new_args{timeout} = $fetchdef->{timeout} / 1000
    if defined $fetchdef->{timeout} && !ref $fetchdef->{timeout}
      && $fetchdef->{timeout} =~ /\A\d+(?:\.\d+)?\z/ && $fetchdef->{timeout} > 0;

  $new_args{SSL_options} = _tls_options($trust) if $trust;

  my $transfer = ref $fetchdef->{transfer} eq 'HASH' ? $fetchdef->{transfer} : {};
  my $download = 'read' eq ($transfer->{direction} // '');
  # A transfer's limits where no alarm holds them: a download waits for its
  # headers within connect, an upload's every socket wait is within idle.
  my $limits = ref $fetchdef->{limits} eq 'HASH' ? $fetchdef->{limits} : {};
  my $bound = $limits->{$download ? 'connect' : 'idle'};
  $new_args{timeout} = $bound / 1000 if defined $bound && $bound > 0;

  my $tiny = _http_client(%new_args);
  local $ProjectNameHTTPHandle::BARE = is_bare($fetchdef);
  my ($moved, $signal) = @{$fetchdef}{qw(moved signal)};
  local $ProjectNameHTTPHandle::MOVED = $moved && sub {
    die "request aborted\n" if ProjectNameHelpers::cancelled($signal);
    return $moved->();
  };
  # A file sent to a link is answered as a stream too: little of its answer is read.
  return _stream_once($tiny, $method, $fullurl, $opts, $fetchdef->{signal}, $limits->{idle}, !$download)
    if ($download || 'link' eq ($transfer->{via} // ''))
      && $tiny->can('_open_handle') && $tiny->can('_prepare_headers_and_cb');

  # A request that got no answer fails the operation.
  my $res = eval {
    local $ProjectNameHTTPHandle::MOST = $most;
    local $ProjectNameHTTPHandle::UNTIL = $fetchdef->{deadline};
    $tiny->request($method, $fullurl, $opts);
  };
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

  my $resp_headers = _joined_headers($res->{headers});

  my $content = $res->{content};
  my $cut = defined $res->{most} && $res->{most} <= length $content;
  my $encoding = lc(defined $resp_headers->{'content-encoding'} ? $resp_headers->{'content-encoding'} : '');
  $encoding =~ s/\A\s+|\s+\z//g;
  if (!defined $res->{most} && defined $content && length $content && $encoding =~ /\A(?:gzip|x-gzip|deflate)\z/) {
    my ($decoded, $derr) = _decode_body($content, $encoding);
    return (undef, $derr) if defined $derr;
    $content = $decoded;
  }

  my $json_body;
  my $unreadable = 0;
  my $text = defined $content && !$cut ? json_text($content) : '';
  if ($text =~ /\S/) {
    my $parsed = eval { local $SIG{__WARN__} = sub { }; $json_body = Voxgig::Struct::parse_json($text); 1 };
    $unreadable = 1 unless $parsed;
  }

  return ({
    'status' => int($res->{status} || 0),
    'statusText' => (defined $res->{reason} ? "$res->{reason}" : ''),
    'headers' => $resp_headers,
    'json' => text_json($cut ? undef : $content, $json_body),
    'body' => $content,
    'unreadable' => $unreadable,
  }, undef);
}

# Names in lower case, and a repeated header as one value.
sub _joined_headers {
  my ($headers) = @_;
  my %out;
  for my $k (keys %{ $headers || {} }) {
    my $v = $headers->{$k};
    $out{lc "$k"} = ref $v eq 'ARRAY' ? join(', ', @$v) : $v;
  }
  return \%out;
}

# The start of a body, decoded as it arrives, `$most` bytes of it at the most,
# and whether the connection stands at its end.
sub _body_start {
  my ($handle, $headers, $most) = @_;
  my ($out, $ended) = ('', 0);
  my $encoding = lc($headers->{'content-encoding'} // '');
  $encoding =~ s/\A\s+|\s+\z//g;
  my $decode = $encoding =~ /\A(?:gzip|x-gzip|deflate)\z/ ? _decoder($encoding) : undef;
  my $next = _body_chunks($handle, $headers, undef, sub {
    my ($left) = @_;
    die "Unexpected end of stream\n" if $left;
    $ended = defined $left;
  });
  while (length $out < $most) {
    my $chunk = $next->();
    last unless defined $chunk;
    $out .= $decode ? $decode->($chunk) : $chunk;
  }
  $decode->() if $decode && length $out < $most;
  return (substr($out, 0, $most), $ended);
}

# Decodes a chunk of a body coded so, and asked for none, dies where the body
# is cut short. What follows the first gzip member is not read.
sub _decoder {
  my ($encoding) = @_;
  my ($held, $inflate, $ended) = ('', undef, 0);
  require Compress::Raw::Zlib;
  my $ok = Compress::Raw::Zlib::Z_OK();
  return sub {
    my ($chunk) = @_;
    unless (defined $chunk) {
      die "response body is not valid $encoding data: unexpected end of file\n"
        if !$ended && ($inflate || length $held);
      return '';
    }
    return '' if $ended;
    $held .= $chunk;
    return '' if !$inflate && length $held < 2;
    unless ($inflate) {
      my $head = unpack 'n', $held;
      my $wrapped = 0x0800 == ($head & 0x0f00) && 0 == $head % 31;
      my $bits = Compress::Raw::Zlib::MAX_WBITS();
      $inflate = Compress::Raw::Zlib::Inflate->new(-WindowBits =>
        'deflate' ne $encoding ? Compress::Raw::Zlib::WANT_GZIP() : $wrapped ? $bits : -$bits);
    }
    my $status = $inflate->inflate($held, my $out);
    $ended = $status == Compress::Raw::Zlib::Z_STREAM_END();
    die "response body is not valid $encoding data: $status\n"
      unless $ended || $status == $ok || $status == Compress::Raw::Zlib::Z_BUF_ERROR();
    return $out // '';
  };
}

# Reads a body a socket read at a time: answers the next chunk, and undef at
# the end, once `$at_end` has heard how much of a stated length is missing: 0
# for a chunked body too, undef for one that ends with its connection.
sub _body_chunks {
  my ($handle, $headers, $signal, $at_end) = @_;
  my $some = sub {
    my ($max) = @_;
    return substr($handle->{rbuf}, 0, $max, '') if length $handle->{rbuf};
    # A stalled read looks at the call's signal as it waits.
    my $waited = 0;
    until ($handle->can_read($POLL)) {
      die "request aborted\n" if ProjectNameHelpers::cancelled($signal);
      $waited += $POLL;
      die "Timed out while waiting for socket to become ready for reading\n"
        if $waited >= ($handle->{timeout} || 60);
    }
    my $r = sysread($handle->{fh}, my $buf, $max);
    die "Could not read from socket: '$!'\n" unless defined $r;
    return $r ? $buf : '';
  };

  my $chunked = ($headers->{'transfer-encoding'} // '') =~ /chunked/i;
  # The feature's rule: a length not all digits, or too long to fit, is
  # undeclared, and the body is read to the connection's end.
  my ($left) = header_integer($headers, 'content-length');
  my ($done, $inchunk) = (0, 0);

  return sub {
    return undef if $done;
    my $chunk;
    if ($chunked) {
      if (0 == $inchunk) {
        my $head = $handle->readline;
        $head =~ /\A([A-Fa-f0-9]+)/ or die "Malformed chunk head\n";
        $inchunk = hex $1;
        if (0 == $inchunk) {
          $handle->read_header_lines;
          $done = 1;
          $at_end->(0);
          return undef;
        }
      }
      $chunk = $some->($inchunk < 65536 ? $inchunk : 65536);
      die "Unexpected end of stream\n" unless length $chunk;
      $inchunk -= length $chunk;
      $handle->read(2) if 0 == $inchunk;
      return $chunk;
    }
    $chunk = defined $left && 0 == $left ? '' : $some->(defined $left && $left < 65536 ? $left : 65536);
    $left -= length $chunk if defined $left;
    if (!length $chunk || (defined $left && 0 == $left)) {
      $done = 1;
      $at_end->($left);
    }
    return length $chunk ? $chunk : undef;
  };
}

# A file transfer's download, read as it is taken: the transport contract's
# response `stream`, a coderef answering the next chunk and undef at the end,
# with the headers known before the first byte. HTTP::Tiny's public request reads
# a whole body before it returns, so this drives its connection methods itself.
# `cancel` closes the connection. `$plain` takes a content coding off.
sub _stream_once {
  my ($tiny, $method, $url, $args, $signal, $idle, $plain) = @_;
  my ($handle, $res);
  my $sent = eval {
    my ($scheme, $host, $port, $path_query, $auth) = $tiny->_split_url($url);
    my $request = {
      method => $method, scheme => $scheme, host => $host, port => $port,
      host_port => ($port == ('https' eq $scheme ? 443 : 80) ? $host : "$host:$port"),
      uri => $path_query, headers => {},
    };
    $handle = $tiny->_open_handle($request, $scheme, $host, $port, $host);
    $tiny->_prepare_headers_and_cb($request, $args, $url, $auth);
    $request->{headers}{connection} = 'close';
    $handle->write_request($request);
    do { $res = $handle->read_response_header } until substr($res->{status}, 0, 1) ne '1';
    1;
  };
  unless ($sent) {
    my $e = "$@";
    $e =~ s/\s+\z//;
    $handle->close if $handle;
    return (undef, length $e ? $e : 'request failed');
  }

  $handle->{timeout} = $idle / 1000 if defined $idle && $idle > 0;

  my $headers = _joined_headers($res->{headers});
  my $done = 'HEAD' eq $method || $res->{status} =~ /^[23]04$/ ? 1 : 0;
  my $next = _body_chunks($handle, $headers, $signal, sub { $handle->close });
  # A file is handed on as it comes, and what a refusal says is no file.
  $plain ||= 400 <= $res->{status};
  if ($plain && ($headers->{'content-encoding'} // '') =~ /\A\s*(gzip|x-gzip|deflate)\s*\z/i) {
    delete $headers->{'content-encoding'};
    my ($coded, $decode) = ($next, _decoder(lc $1));
    $next = sub { my $chunk = $coded->(); my $text = $decode->($chunk); defined $chunk ? $text : undef };
  }

  return ({
    'status' => int($res->{status} || 0),
    'statusText' => (defined $res->{reason} ? "$res->{reason}" : ''),
    'headers' => $headers,
    'stream' => sub { $done ? undef : $next->() },
    'cancel' => sub { $done = 1; $handle->close if $handle },
    'json' => sub { undef },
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

  my ($checked, $changed) = bare_checked($ctx, $fullurl, $fetchdef);
  return (undef, $changed) unless defined $checked;
  $fetchdef = $checked;

  my $mode = $ctx->{client}{mode};
  $mode = '' unless defined $mode;
  if ('live' ne $mode) {
    return (undef, $ctx->make_error('fetch_mode_block',
      "Request blocked by mode: \"$mode\" (URL was: \"$fullurl\")"));
  }

  if (ProjectNameHelpers::is_true(ProjectNameOption::feature_option($ctx, 'test', 'active'))) {
    return (undef, $ctx->make_error('fetch_test_block',
      "Request blocked as test feature is active (URL was: \"$fullurl\")"));
  }

  my $sys_fetch = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'system.fetch'});
  return (undef, $ctx->make_error('fetch_invalid',
    $ProjectNameOption::OPTION{'system.fetch'}{path} . ' is not a valid function'))
    if defined $sys_fetch && ref $sys_fetch ne 'CODE';

  # Every attempt and every hop: a file can have grown since the last one.
  my $base = sub {
    my ($url, $def) = @_;
    my $failure = check_empty($def);
    return (undef, $failure) if defined $failure;
    return defined $sys_fetch ? $sys_fetch->($url, $def) : $DefaultHttpFetch->($url, $def, $ctx, $fullurl);
  };
  # A transfer, or a request carrying a file, is held to the hop rule
  # whatever fetch sends it.
  my $governed = governed($ctx, $fetchdef);
  my $send = sub {
    my ($def) = @_;
    my $follows = $governed && (!defined $def->{redirect} || 'follow' eq $def->{redirect});
    return $follows ? follow_redirects($ctx, $base, $fullurl, $def) : $base->($fullurl, $def);
  };
  return defined transfer_of($ctx, $fetchdef) ? timed_transfer($ctx, $fetchdef, $send, !defined $sys_fetch)
    : $send->($fetchdef);
};

# The one way to send a request to another origin: bare, with the headers
# given and nothing of the client's. A credential among them is the link's
# own, sent as stated and masked for this call.
# (ProjectNameContext $ctx, Str $fullurl, HashRef|undef $spec) -> (HashRef|undef, ProjectNameError|undef)
sub bare_request {
  my ($ctx, $fullurl, $spec) = @_;
  $spec = {} unless Voxgig::Struct::ismap($spec);
  my $given = Voxgig::Struct::ismap($spec->{headers}) ? $spec->{headers} : {};
  my %headers;
  for my $name (sort keys %$given) {
    my $value = $given->{$name} // '';
    $value = "$value";
    $headers{ lc $name } = $value;
    stated($ctx, $value) if _is_credential($ctx, $name, $value);
  }
  my $method = defined $spec->{method} && !ref $spec->{method} ? uc "$spec->{method}" : '';
  my $fetchdef = { method => ('' eq $method ? 'GET' : $method), headers => \%headers,
    credentials => 'omit' };
  for my $key (qw(body signal transfer reopen)) {
    $fetchdef->{$key} = $spec->{$key} if defined $spec->{$key};
  }
  my $record = mark_bare($fullurl, $fetchdef)->{bare};
  my $out = $ctx->{out};
  $out->{bare} = [(Voxgig::Struct::islist($out->{bare}) ? @{ $out->{bare} } : ()), $record];
  # What bare_of asks once this has returned: the last request to each URL.
  $out->{bared} = [(grep { $_->{url} ne "$fullurl" }
    Voxgig::Struct::islist($out->{bared}) ? @{ $out->{bared} } : ()), $record];
  my @got;
  my $sent = eval { @got = $ctx->{utility}{fetcher}->($ctx, $fullurl, $fetchdef); 1 };
  my $died = $@;
  $out->{bare} = [grep { $_ != $record } @{ $out->{bare} }];
  die $died unless $sent;
  return @got;
}

# The whole value, and the token after a scheme word.
# (ProjectNameContext $ctx, Str $value) -> undef
sub stated {
  my ($ctx, $value) = @_;
  my $utility = Voxgig::Struct::ismap($ctx) ? $ctx->{utility} : undef;
  my $add = Voxgig::Struct::ismap($utility) ? $utility->{clean_add_call} : undef;
  return unless ref $add eq 'CODE';
  $add->($ctx, $value);
  (my $trimmed = $value) =~ s/\A\s+|\s+\z//g;
  my ($token) = $trimmed =~ /\A[A-Za-z][A-Za-z0-9_.+-]*\s+(\S+)\z/;
  $add->($ctx, $token) if defined $token;
  return;
}

1;
