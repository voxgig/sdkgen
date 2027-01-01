# ProjectName SDK utility: transfer

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use JSON::PP ();
use Scalar::Util ();
use Time::HiRes ();
use Hash::Util::FieldHash ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/option.pm"));

package ProjectNameUtilities;

# A file transfer is bounded by connect and idle time, never by a deadline on
# the whole exchange.
our $TRANSFER_CONNECT = 10000;
our $TRANSFER_IDLE = 30000;

my @LOOPBACK = ('127.0.0.1', '[::1]', 'localhost');
my @IDEMPOTENT = qw(GET HEAD OPTIONS PUT DELETE TRACE);

# The shortest text in a URL's query that is taken for a secret by its length.
my $SECRET_LENGTH = 16;
my $STATED_LENGTH = 8;

my $MEDIA_TYPE = qr{\A(?:application|audio|font|image|message|model|multipart|text|video)/};

my $CANONICAL = JSON::PP->new->canonical->allow_nonref->allow_blessed->convert_blessed;

# The fetch definitions already under a transfer's limits, by identity: each with
# what a transport that tells of a body's moves asks for, and is given `moved`.
Hash::Util::FieldHash::fieldhash(my %TIMED);

# What a transport sends at once of a body held in memory.
our $PIECE = 65536;

# Windows perl has no Time::HiRes::alarm. Probing it cancels a pending
# alarm, so the remainder is armed again.
our $ALARM = eval { my $left = Time::HiRes::alarm(0); Time::HiRes::alarm($left) if $left; 1 } ? 1 : 0;

# The process has one alarm, which stands for the next of these to fall due:
# the limits that run, the outermost first, of which the first $HELD wait, and
# an alarm that the application had set.
our @LIMITS;
our $HELD = 0;
our $THEIRS;

# What HTTP::Tiny and the download's reader say when a socket wait ends.
my $SOCKET_TIMEOUT = qr/Timed out while waiting for socket|Could not connect to .*timed out/i;

# The transfer record a request carries: the fetch definition's mark, else
# the call's own. A call by a link also sends the request that asks for the
# link, which carries none: its record is the leg's, while one is on its way.
# (ProjectNameContext $ctx, HashRef $fetchdef) -> HashRef|undef
sub transfer_of {
  my ($ctx, $fetchdef) = @_;
  return $fetchdef->{transfer} if ref $fetchdef eq 'HASH' && ref $fetchdef->{transfer} eq 'HASH';
  my $own = call_transfer($ctx);
  return $own && 'link' eq ($own->{via} // '') && !$own->{leg} ? undef : $own;
}

# (ProjectNameContext $ctx) -> HashRef|undef
sub call_transfer {
  my ($ctx) = @_;
  my ($found) = grep { ref $_ eq 'HASH' }
    ref $ctx ? ($ctx->{transfer}, $ctx->{ctrl} ? $ctx->{ctrl}{transfer} : undef) : ();
  return $found;
}

sub _binary_options {
  my ($ctx) = @_;
  return ProjectNameOption::feature_options(ref $ctx ? $ctx : undef, 'binary');
}

# A numeric option: a whole number within 2^53 - 1, at least `$min`;
# anything else takes the default, never "no limit". Perl reads a string of
# digits as the number it spells.
# (Any $value, Any $fallback, Any $min) -> Int|Any
sub numeric_option {
  my ($value, $fallback, $min) = @_;
  return safe_digits($value) && ($min // 0) <= $value ? 0 + $value : $fallback;
}

# Zero switches a limit off.
# (ProjectNameContext $ctx) -> HashRef
sub transfer_limits {
  my ($ctx) = @_;
  my $opts = _binary_options($ctx);
  return (numeric_option($opts->{connect}, $TRANSFER_CONNECT),
    numeric_option($opts->{idle}, $TRANSFER_IDLE));
}

# `bytes <first>-<last>/<total or *>`, digits only and within 2^53 - 1,
# first <= last < total; undef for anything else.
# (Str|undef $header) -> HashRef|undef
sub content_range {
  my ($header) = @_;
  my $text = defined $header ? "$header" : '';
  $text =~ s/\A\s+|\s+\z//g;
  my ($first, $last, $total) = $text =~ m{\Abytes (\d+)-(\d+)/(\d+|\*)\z};
  return undef unless defined $first && safe_digits($first) && safe_digits($last);
  $total = undef if '*' eq $total;
  return undef if $last < $first || (defined $total && (!safe_digits($total) || $total <= $last));
  return { first => 0 + $first, last => 0 + $last, (defined $total ? (total => 0 + $total) : ()) };
}

# A 206's range is the one asked for: `{ start, length }` from its start to
# its end, or the file's end; `{ last }` the file's last bytes, all of them.
# (Any $asked, Any $answered) -> Bool
sub range_answered {
  my ($asked, $answered) = @_;
  return 0 unless ref $asked eq 'HASH' && ref $answered eq 'HASH';
  my $total = $answered->{total};
  if (defined $asked->{last}) {
    return 0 unless defined $total;
    my $from = $total - $asked->{last};
    return $answered->{last} == $total - 1 && $answered->{first} == (0 < $from ? $from : 0) ? 1 : 0;
  }
  my $end = $asked->{start} + $asked->{length} - 1;
  $end = $total - 1 if defined $total && $total - 1 < $end;
  return $answered->{first} == $asked->{start} && $answered->{last} == $end ? 1 : 0;
}

# A failure while a body was read, as the SDK's own: one it already coded
# stands; anything else is a truncated transfer, the cause kept unseen.
# (ProjectNameContext $ctx, Any $err, Int $count, Int|undef $total) -> ProjectNameError
sub body_failure {
  my ($ctx, $err, $count, $total) = @_;
  my $code = Scalar::Util::blessed($err) && $err->can('code') ? ($err->code // '') : '';
  return $err if $code =~ /\Abinary_/ || 'timeout' eq $code || 'request_aborted' eq $code;
  my $failed = $ctx->make_error('binary_truncated', "The transfer stopped after $count"
    . (defined $total ? " of $total" : '') . ' bytes.');
  $failed->cause($err);
  return $failed;
}

# (Str $type) -> Str
sub essence {
  my ($type) = @_;
  my ($e) = split /;/, (defined $type ? "$type" : '');
  $e = defined $e ? lc $e : '';
  $e =~ s/\A\s+|\s+\z//g;
  return $e;
}

# The codings an answer lists, '' where it lists none but identity.
# (HashRef $headers) -> Str
sub content_coding {
  my ($headers) = @_;
  return join ', ', grep { '' ne $_ && 'identity' ne $_ }
    map { my $c = lc $_; $c =~ s/\A\s+|\s+\z//g; $c } split /,/, header_value($headers, 'content-encoding');
}

# A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
# (HashRef|undef $point, Any $answered) -> Bool
sub declared_type {
  my ($point, $answered) = @_;
  return 0 if '' eq $answered;
  my $res = ProjectNameHelpers::gp($point, 'response');
  my $alts = ProjectNameHelpers::gp($res, 'alternatives');
  my @declared = grep { '' ne $_ } map { essence($_) } (ProjectNameHelpers::gp($res, 'media'),
    map { ProjectNameHelpers::gp($_, 'media') } (ref $alts eq 'ARRAY' ? @$alts : ()));
  for my $media (@declared) {
    return 1 if $media eq $answered || '*/*' eq $media
      || ($media =~ m{/\*\z} && 0 == index($answered, substr($media, 0, -1)));
  }
  return 0;
}

# What a file answer must be before a byte of it is taken: uncoded where
# `identity` holds, and of a type the operation, or its link, declares. A link
# that takes any type takes a file whose server states none. Its essence.
# (ProjectNameContext $ctx, HashRef $headers, Bool $identity, Str? $linked) -> Str
sub answered_file {
  my ($ctx, $headers, $identity, $linked) = @_;
  my $coding = content_coding($headers);
  die $ctx->make_error('binary_type_unexpected', 'The server answered a file compressed '
    . "(content-encoding $coding), which a file transfer never decodes.")
    if '' ne $coding && $identity;
  my $type = essence(header_value($headers, 'content-type'));
  my $point = defined $linked ? { response => { media => $linked } } : $ctx->{point};
  die $ctx->make_error('binary_type_unexpected', 'The server answered '
    . ('' eq $type ? 'no media type' : $type) . ' where the '
    . (defined $linked ? 'link' : 'operation') . ' declares '
    . essence(ProjectNameHelpers::gpath($point, 'response.media')) . '.')
    unless '*/*' eq ($linked // '') || declared_type($point, $type);
  return $type;
}

# A body's count against its declared length: past it as it arrives, short
# of it at the end.
# (ProjectNameContext $ctx, Int $count, Int|undef $length, Bool $ended) -> ProjectNameError|undef
sub length_failure {
  my ($ctx, $count, $length, $ended) = @_;
  return undef unless defined $length;
  return $ctx->make_error('binary_truncated', "The server sent more than the $length bytes it "
    . 'declared.') if $length < $count;
  return $ctx->make_error('binary_truncated', "The server sent $count of the $length bytes it "
    . 'declared.') if $ended && $count != $length;
  return undef;
}

# (ProjectNameContext $ctx) -> ArrayRef[Str]
sub transfer_hosts {
  my ($ctx) = @_;
  my $hosts = _binary_options($ctx)->{hosts};
  return () unless Voxgig::Struct::islist($hosts);
  return map { my $h = lc $_; $h =~ s/^\s+|\s+$//g; $h }
    grep { defined $_ && !ref $_ && '' ne $_ } @$hosts;
}

# (HashRef|undef $transfer, HashRef $fetchdef) -> Bool
sub is_upload {
  my ($transfer, $fetchdef) = @_;
  return 1 if ref $transfer eq 'HASH' && 'write' eq ($transfer->{direction} // '');
  return ref $fetchdef eq 'HASH' && defined $fetchdef->{body} ? 1 : 0;
}

# The bytes a transfer moved, for a record of it; never the bytes themselves.
# (ProjectNameContext $ctx) -> HashRef|undef
sub transfer_moved {
  my ($ctx) = @_;
  my $transfer = call_transfer($ctx);
  return undef unless ref $transfer eq 'HASH';
  my %moved = (slot => '' . ($transfer->{slot} // ''), direction => '' . ($transfer->{direction} // ''));
  $moved{via} = 'link' if 'link' eq ($transfer->{via} // '');
  # A stream handed to the caller is read after the record: it has no count.
  return { %moved, streamed => 1 } if $transfer->{streamed};
  my $bytes = $transfer->{count};
  unless (defined $bytes && !ref $bytes && Scalar::Util::looks_like_number($bytes)) {
    my $body = 'read' eq ($transfer->{direction} // '') ? $transfer->{bytes}
      : ($ctx->{spec} ? $ctx->{spec}{body} : undef);
    if (defined $body && !ref $body) {
      my $b = "$body";
      utf8::encode($b) if utf8::is_utf8($b);
      $bytes = length $b;
    }
    else {
      $bytes = 0;
    }
  }
  return { %moved, bytes => 0 + $bytes };
}

# A URL's parts: scheme, host (with any port), host name, port, path, query.
# (Str $url) -> HashRef|undef
sub parse_url {
  my ($url) = @_;
  my ($scheme, $host, $path, $query) =
    "$url" =~ m{\A([A-Za-z][A-Za-z0-9+.-]*):(?://([^/?#]*))?([^?#]*)(?:\?([^#]*))?};
  return undef unless defined $scheme;
  $host //= '';
  $host =~ s/\A[^@]*@//;
  my ($name, $port) = $host =~ /\A(\[[^\]]*\]|[^:]*)(?::(\d*))?\z/;
  $scheme = lc $scheme;
  $port = ('https' eq $scheme ? 443 : 80) unless defined $port && length $port;
  return { scheme => $scheme, host => lc $host, hostname => lc($name // ''), port => $port,
    path => ('' eq ($path // '') ? '/' : $path), query => $query };
}

sub _url_origin {
  my ($u) = @_;
  return $u->{scheme} . '://' . $u->{hostname} . ':' . $u->{port};
}

sub _unescape {
  my ($s) = @_;
  $s =~ tr/+/ /;
  $s =~ s/%([0-9A-Fa-f]{2})/chr(hex $1)/ge;
  return $s;
}

# What a capability URL holds that is a secret: the whole of it, its query, and
# each value there that may be one.
# (ProjectNameContext $ctx, Str $url) -> List of Str
sub capability_forms {
  my ($ctx, $url) = @_;
  my $u = parse_url($url);
  return "$url" unless $u;
  my $query = $u->{query} // '';
  my ($rawhost) = "$url" =~ m{\A[^:]*://([^/?#]*)};
  my @forms = ("$url", ($rawhost // $u->{host}) . $u->{path} . ('' eq $query ? '' : "?$query"));
  return @forms if '' eq $query;
  push @forms, $query;
  for my $pair (split /&/, $query) {
    my ($name, $value) = map { _unescape($_) } split /=/, $pair, 2;
    push @forms, $value if '' ne ($value // '') && secret_value($ctx, $name, $value);
  }
  return @forms;
}

# A capability URL on another origin is a secret of this call from the moment it
# is seen.
# (ProjectNameContext $ctx, Str $url) -> undef
sub register_capability {
  my ($ctx, $url) = @_;
  my $add = ref $ctx && $ctx->{utility} ? $ctx->{utility}{clean_add_call} : undef;
  return unless ref $add eq 'CODE';
  $add->($ctx, $_) for capability_forms($ctx, $url);
  return;
}

# What a link states as a header or a form field is a secret of its call too,
# but for a media type, a short word, or a number whose name does not say so.
# (ProjectNameContext $ctx, HashRef|undef $stated) -> undef
sub register_stated {
  my ($ctx, $stated) = @_;
  my $add = ref $ctx && $ctx->{utility} ? $ctx->{utility}{clean_add_call} : undef;
  return unless ref $add eq 'CODE' && ref $stated eq 'HASH';
  for my $name (sort keys %$stated) {
    my $value = '' . ($stated->{$name} // '');
    my @held = grep {
      secret_value($ctx, $name, $_, /\A\d+(?:\.\d+)?\z/ ? 9**9**9 : $STATED_LENGTH)
    } split ' ', $value;
    next unless @held;
    $add->($ctx, $_) for $value, @held;
  }
  return;
}

# By its name, or as text too long for a word. A signed URL states plain values
# too, such as `host` and `3600`, which a mask would hide wherever they occur.
# (ProjectNameContext $ctx, Str $name, Str $value, Num? $length) -> Bool
sub secret_value {
  my ($ctx, $name, $value, $length) = @_;
  my $secret = $ctx->{utility}{clean_secret};
  return 1 if ref $secret eq 'CODE' && $secret->($ctx, $name, '');
  utf8::decode($value);
  return ($length // $SECRET_LENGTH) <= length $value && $value !~ /\s/ && $value !~ $MEDIA_TYPE ? 1 : 0;
}

# A Location an answer gives on another origin than the request's names a
# resource there, such as an upload session: a capability from the moment
# the answer arrives.
# (ProjectNameContext $ctx, Str $requested, ProjectNameResponse $response) -> undef
sub register_location {
  my ($ctx, $requested, $response) = @_;
  my $location = ref $response eq 'HASH' ? header_value($response->{headers}, 'location') : '';
  return if '' eq $location;
  my $to = resolve_location("$requested", $location);
  my $from = parse_url("$requested");
  my $at = defined $to ? parse_url($to) : undef;
  return unless $from && $at;
  register_capability($ctx, $to) if _url_origin($from) ne _url_origin($at);
  return;
}

# An answer the SDK does not hand on, its body unread.
# (HashRef|ProjectNameResponse|undef $res) -> undef
sub cancel_body {
  my ($res) = @_;
  eval { $res->{cancel}->(); 1 }
    if 'HASH' eq (Scalar::Util::reftype($res) // '') && ref $res->{cancel} eq 'CODE';
  return;
}

sub _loopback {
  my ($u) = @_;
  return (grep { $_ eq $u->{hostname} } @LOOPBACK) ? 1 : 0;
}

sub _host_listed {
  my ($ctx, $u) = @_;
  return (grep { $_ eq $u->{hostname} || $_ eq $u->{host} } transfer_hosts($ctx)) ? 1 : 0;
}

# Why a file transfer may not go from one URL to another by its scheme, each
# given as parse_url reads it.
# (HashRef|undef $from, HashRef|undef $to) -> Str|undef
sub scheme_refusal {
  my ($from, $to) = @_;
  return 'it leaves http and https'
    unless $to && ('http' eq $to->{scheme} || 'https' eq $to->{scheme});
  return $from && 'https' eq $from->{scheme} && 'http' eq $to->{scheme} ? 'it leaves https for http' : undef;
}

# Why a file transfer may not reach a URL on another origin.
# (ProjectNameContext $ctx, HashRef|undef $from, HashRef $to) -> Str|undef
sub host_refusal {
  my ($ctx, $from, $to) = @_;
  my $listed = _host_listed($ctx, $to);
  return "its host is not one the binary feature's hosts option names"
    if !$listed && transfer_hosts($ctx);
  return 'another origin is reached only over https'
    if 'http' eq $to->{scheme} && !$listed && !($from && _loopback($from) && _loopback($to));
  return undef;
}

# Why a file transfer may not take a redirect hop, or undef.
# (ProjectNameContext $ctx, HashRef|undef $transfer, HashRef $fetchdef, Any $fromurl, Any $tourl) -> Str|undef
sub hop_refusal {
  my ($ctx, $transfer, $fetchdef, $fromurl, $tourl) = @_;
  my $from = parse_url($fromurl);
  my $to = parse_url($tourl);
  my $scheme = scheme_refusal($from, $to);
  return $scheme if defined $scheme || _url_origin($from) eq _url_origin($to);
  return 'an upload never follows a redirect to another origin'
    if is_upload($transfer, $fetchdef) && !_host_listed($ctx, $to);
  return host_refusal($ctx, $from, $to);
}

# Why a file transfer may not go to the URL a link states, or undef. `$fromurl`
# is the request that answered the link, where its URL can be read. An upload may
# go to another origin: the API's own answer names it.
# (ProjectNameContext $ctx, Any $fromurl, Str $tourl) -> Str|undef
sub link_refusal {
  my ($ctx, $fromurl, $tourl) = @_;
  my $from = defined $fromurl ? parse_url($fromurl) : undef;
  my $to = parse_url($tourl);
  my $scheme = scheme_refusal($from, $to);
  return $scheme if defined $scheme;
  my ($user) = "$tourl" =~ m{\A[^:]*://([^/?#]*)@};
  return 'it holds a user name or a password' if ($user // '') =~ /[^:]/;
  return $from && _url_origin($from) eq _url_origin($to) ? undef : host_refusal($ctx, $from, $to);
}

# A match to compare. A number that was sent may since read as a string.
sub _match_plain {
  my ($value) = @_;
  return { map { ($_ => _match_plain($value->{$_})) } keys %$value } if ref $value eq 'HASH';
  return [map { _match_plain($_) } @$value] if ref $value eq 'ARRAY';
  return ref $value ? $value : '' . ($value // '');
}

# Whether a token's match is the call's. The token that an error carries is a
# cleaned copy, its match too.
# (ProjectNameContext $ctx, Any $held, HashRef|undef $match) -> Bool
sub same_match {
  my ($ctx, $held, $match) = @_;
  my ($token, @own) = map { $CANONICAL->encode(_match_plain($_ // {})) }
    $held, $match, $ctx->{utility}{clean}->($ctx, $match // {});
  return (grep { $_ eq $token } @own) ? 1 : 0;
}

# (ProjectNameContext $ctx, Int $status, Str $why) -> ProjectNameError
sub redirect_refused {
  my ($ctx, $status, $why) = @_;
  return $ctx->make_error('binary_redirect_refused', 'The file transfer was answered by a '
    . "redirect ($status) that it does not follow: $why.");
}

# A method whose request may be sent again with the same effect, or one the
# idempotency feature keyed.
# (ProjectNameContext $ctx, HashRef $fetchdef) -> Bool
sub idempotent {
  my ($ctx, $fetchdef) = @_;
  my $method = uc($fetchdef->{method} // 'GET');
  return 1 if grep { $_ eq $method } @IDEMPOTENT;
  my $header = ProjectNameOption::feature_option($ctx, 'idempotency', 'header');
  my $name = lc(defined $header && !ref $header && '' ne $header ? $header : 'idempotency-key');
  return (grep { $name eq lc $_ } keys %{ $fetchdef->{headers} || {} }) ? 1 : 0;
}

# (Any $body) -> Bool
sub is_stream_body {
  my ($body) = @_;
  return 0 unless ref $body;
  return 1 if ref $body eq 'CODE' || Scalar::Util::openhandle($body);
  return Scalar::Util::blessed($body) && $body->can('read') ? 1 : 0;
}

# The body for another attempt: a stream only from its reopen, never a stream
# read twice and never one buffered to make it re-sendable. Answers
# (body, spent).
# (HashRef $fetchdef) -> HashRef
sub resend_body {
  my ($fetchdef) = @_;
  return ($fetchdef->{body}, 0) unless is_stream_body($fetchdef->{body});
  return ($fetchdef->{reopen}->(), 0) if ref $fetchdef->{reopen} eq 'CODE';
  return (undef, 1);
}

# A request that failed and cannot go again, with its failure as the cause.
# (ProjectNameContext $ctx, HashRef|undef $res, Any $err, Str $again) -> ProjectNameError
sub body_spent {
  my ($ctx, $res, $err, $again) = @_;
  my $failed = defined $err ? (Scalar::Util::blessed($err) ? $err->msg : "$err")
    : 'status ' . (Voxgig::Struct::ismap($res) ? $res->{status} : 'none');
  my $spent = $ctx->make_error('binary_source_spent', "The request failed ($failed) and is "
    . "not $again: its body is a stream, which cannot be sent again.");
  $spent->cause(defined $err ? $err : $res);
  return $spent;
}

# A request that states no bytes is whole with its headers, so what its body
# gives is read before they go.
# (HashRef $fetchdef) -> Any
sub check_empty {
  my ($fetchdef) = @_;
  return undef unless ref $fetchdef->{body} eq 'CODE'
    && '0' eq header_value($fetchdef->{headers}, 'content-length');
  return eval { $fetchdef->{body}->(); 1 } ? undef : $@;
}

my @BODY_FAULTS = qw(cut stall corrupt);

# Faults inside an answer's body, for a simulated network: the body fails
# after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
# applies to the next `times` answers (default 1) to a file transfer that
# have a 2xx status and a body; any other answer passes untouched and leaves
# the count as it was.
# (HashRef $spec, CodeRef $sleep) -> CodeRef
sub body_faults {
  my ($spec, $sleep) = @_;
  $spec = undef unless ref $spec eq 'HASH';
  my %left;
  for my $kind (@BODY_FAULTS) {
    my $fault = $spec ? $spec->{$kind} : undef;
    $left{$kind} = ref $fault eq 'HASH' ? numeric_option($fault->{times}, 1) : 0;
  }
  return sub {
    my ($ctx, $res, $fetchdef) = @_;
    return $res unless $spec && ref $res eq 'HASH' && transfer_of($ctx, $fetchdef);
    my $raw = defined $res->{stream} ? $res->{stream} : $res->{body};
    my $status = $res->{status};
    return $res unless (ref $raw eq 'CODE' || (defined $raw && !ref $raw)
      || (ref $raw && Scalar::Util::openhandle($raw)))
      && safe_digits($status) && 200 <= $status && $status < 300;
    my %apply;
    for my $kind (@BODY_FAULTS) {
      next unless 0 < $left{$kind};
      $left{$kind} -= 1;
      $apply{$kind} = $spec->{$kind};
    }
    return $res unless %apply;
    return { %$res, stream => _faulty_body($ctx, $raw, \%apply, $sleep), body => undef };
  };
}

sub _faulty_body {
  my ($ctx, $raw, $apply, $sleep) = @_;
  my $cut = $apply->{cut} ? numeric_option($apply->{cut}{after}, 0) : undef;
  my $stall = $apply->{stall} ? numeric_option($apply->{stall}{after}, 0) : undef;
  my $corrupt = $apply->{corrupt} ? numeric_option($apply->{corrupt}{at}, 0) : undef;
  my @marks = grep { defined } ($cut, $stall);
  my $next = ref $raw eq 'CODE' ? $raw
    : ref $raw ? sub { my $n = read($raw, my $chunk, 65536); $n ? $chunk : undef }
    : do { my $whole = $raw; sub { my $out = $whole; $whole = undef; $out } };
  my ($at, $pending, $ended, $stalled, $broken) = (0, '', 0, 0, undef);
  my $cutting = sub {
    $broken //= $ctx->make_error('netsim_cut', "Simulated connection cut after $cut bytes");
    die $broken;
  };

  # Each chunk split at the marks, so a cut or a stall falls on its byte.
  return sub {
    die $broken if $broken;
    while ('' eq $pending) {
      return undef if $ended;
      my $chunk = $next->();
      unless (defined $chunk) {
        $ended = 1;
        $cutting->() if defined $cut && $cut <= $at;
        return undef;
      }
      $pending = "$chunk";
      utf8::encode($pending) if utf8::is_utf8($pending);
    }
    my $len = length $pending;
    my ($mark) = sort { $a <=> $b } grep { $at < $_ && $_ < $at + $len } @marks;
    my $piece = defined $mark ? substr($pending, 0, $mark - $at, '') : $pending;
    $pending = '' unless defined $mark;
    if (defined $corrupt && $at <= $corrupt && $corrupt < $at + length $piece) {
      substr($piece, $corrupt - $at, 1) = chr(ord(substr($piece, $corrupt - $at, 1)) ^ 0xff);
    }
    $cutting->() if defined $cut && $cut <= $at;
    if (defined $stall && !$stalled && $stall <= $at) {
      $stalled = 1;
      $sleep->(numeric_option($apply->{stall}{ms}, 0));
    }
    $at += length $piece;
    return $piece;
  };
}

# (ProjectNameContext $ctx, Str $kind, Int $ms) -> ProjectNameError
sub timeout_error {
  my ($ctx, $kind, $ms) = @_;
  my $err = $ctx->make_error('timeout', 'File transfer ' . ('connect' eq $kind
    ? 'did not start within its connect timeout' : 'moved no byte within its idle timeout')
    . " of ${ms}ms");
  $err->{timeout} = { kind => $kind, ms => $ms };
  return $err;
}

# A response's cancel that runs once, whoever asks first: the read a limit
# ends, or the caller.
# (CodeRef|Any $cancel) -> CodeRef|Any
sub _once {
  my ($cancel) = @_;
  return $cancel unless ref $cancel eq 'CODE';
  my $done = 0;
  return sub { $cancel->(@_) unless $done++ };
}

sub _next_due {
  my ($next) = sort { $a->{due} <=> $b->{due} }
    grep { $_ && defined $_->{due} } $THEIRS, @LIMITS[$HELD .. $#LIMITS];
  return $next;
}

sub _next_alarm {
  return unless @LIMITS || $THEIRS;
  my $next = _next_due() or return Time::HiRes::alarm(0);
  my $left = $next->{due} - Time::HiRes::time();
  return 0.0001 < $left ? Time::HiRes::alarm($left) : kill('ALRM', $$);
}

# A signal can come late, for a limit that has ended or was moved on.
sub _ring_alarm {
  my $alarm = _next_due() or return;
  return _next_alarm() if 0.001 < $alarm->{due} - Time::HiRes::time();
  $alarm->{due} = undef;
  $alarm->{rang} = 1;
  my $ok = eval { $alarm->{ring}->(); 1 };
  my $e = $@;
  # What their handler throws gets out of the work before a limit that has
  # passed as well ends it.
  my $soon = !$ok && $THEIRS && $alarm == $THEIRS ? Time::HiRes::time() + 1 : 0;
  $_->{due} = $soon for grep { defined $_->{due} && $_->{due} < $soon } @LIMITS;
  _next_alarm();
  return if $ok;
  $_->{threw} = $_ == $alarm for grep { $_ } $THEIRS, @LIMITS;
  die $e;
}

# The application's handler runs as with no call going on: it may set the next
# alarm, or another handler. The default action, which ends the program, waits
# until the handler that calls this has returned.
sub _ring_theirs {
  my $theirs = $THEIRS;
  my $handler = $theirs->{handler};
  return if 'IGNORE' eq $handler;
  if ('DEFAULT' eq $handler) {
    $SIG{ALRM} = 'DEFAULT';
    return kill('ALRM', $$);
  }
  local @LIMITS;
  local $HELD = 0;
  local $THEIRS;
  local $SIG{ALRM} = $handler;
  no strict 'refs';
  my $ok = eval { &$handler('ALRM'); 1 };
  my $e = $@;
  my $left = Time::HiRes::alarm(0);
  $theirs->{due} = Time::HiRes::time() + $left if 0 < $left;
  $theirs->{handler} = $SIG{ALRM} || 'DEFAULT';
  die $e unless $ok;
  return;
}

# (HashRef $own, Int $ms) -> Any
sub _limit {
  my ($own, $ms) = @_;
  $own->{ms} = $ms;
  $own->{due} = 0 < $ms ? Time::HiRes::time() + $ms / 1000 : undef;
  return _next_alarm();
}

# The longest of the limits that run, in milliseconds, 0 where none does.
# () -> Num
sub running_limit {
  my ($most) = sort { $b <=> $a } map { $_->{ms} } grep { defined $_->{due} } @LIMITS[$HELD .. $#LIMITS];
  return $most // 0;
}

# Runs the work under a limit, whose `ring` dies. False where the limit passed.
# An alarm that the application had set goes on, in the work and after it. With
# $hold the limits around this one wait until the work has ended.
# (Int $ms, HashRef $own, CodeRef $work, Bool $hold) -> Bool
sub alarmed {
  my ($ms, $own, $work, $hold) = @_;
  # In a callback, such as a fetch of its own, the application may have taken
  # the alarm: a call from there starts as with no other going on.
  my $within = @LIMITS && ref $SIG{ALRM} && \&_ring_alarm == $SIG{ALRM};
  my $left = $within ? 0 : Time::HiRes::alarm(0);
  local @LIMITS = $within ? @LIMITS : ();
  local $HELD = $within ? $HELD : 0;
  local $THEIRS = $within ? $THEIRS : undef;
  $THEIRS = { due => Time::HiRes::time() + $left, handler => $SIG{ALRM} || 'DEFAULT', ring => \&_ring_theirs }
    if 0 < $left;
  my ($ok, $e);
  {
    local @LIMITS = (@LIMITS, $own);
    local $HELD = $hold ? $#LIMITS : $HELD;
    local $SIG{ALRM} = \&_ring_alarm;
    # One statement, so that no signal falls between the work and its end.
    ($ok, $e, $own->{due}) = (scalar(eval { _limit($own, $ms); $work->(); 1 }), $@, undef);
    Time::HiRes::alarm(0);
  }
  $SIG{ALRM} = $THEIRS->{handler} if $THEIRS && !@LIMITS;
  _next_alarm();
  die $e unless $ok || $own->{threw};
  return !$own->{rang};
}

# How many pieces a body held in memory comes to, 0 for any other.
# (Any $body) -> Int
sub _pieces {
  my ($body) = @_;
  return defined $body && !ref $body ? int((length($body) + $PIECE - 1) / $PIECE) : 0;
}

# Runs one exchange of a file transfer under its connect and idle limits:
# connect until the first byte moves either way (a request body chunk pulled
# or the response headers read), then idle between bytes, the response body
# included. Perl's transports are synchronous, so each limit is an alarm
# around the blocking call, which it interrupts; the idle limit runs while a
# read of the body is waiting, not while the caller holds the reader. Of a body
# held in memory a transport that `$tells` calls `moved` for each piece; one
# that does not is given the time of them all.
# (ProjectNameContext $ctx, HashRef $fetchdef, CodeRef $send, Bool $tells) -> (HashRef|undef, Any)
sub timed_transfer {
  my ($ctx, $fetchdef, $send, $tells) = @_;
  my ($connect, $idle) = transfer_limits($ctx);
  if (my $hear = $TIMED{$fetchdef}) {
    return $send->($tells ? { %$fetchdef, moved => $hear->() } : $fetchdef);
  }
  return $send->($fetchdef) if 0 >= $connect && 0 >= $idle;
  return socket_timed_transfer($ctx, $fetchdef, $send, $connect, $idle, $tells) unless $ALARM;

  my $phase = 'connect';
  my $expired;
  my $own = { ring => sub {
    $expired //= timeout_error($ctx, $phase, 'connect' eq $phase ? $connect : $idle);
    die $expired;
  } };

  my $moved = sub { $phase = 'idle'; return _limit($own, $idle) };
  my $tick = sub {
    my ($source) = @_;
    return sub {
      die $expired if $expired;
      my $chunk = $source->();
      $moved->();
      return $chunk;
    };
  };

  # Not for a fetch of the caller's, which may keep what it is given.
  my %def = (%$fetchdef, $tells ? (moved => $moved) : ());
  $def{body} = $tick->($fetchdef->{body}) if ref $fetchdef->{body} eq 'CODE';
  $def{reopen} = sub { $tick->($fetchdef->{reopen}->()) } if ref $fetchdef->{reopen} eq 'CODE';
  # A retry beneath ends with the limit.
  my $signal = $fetchdef->{signal};
  $def{signal} = sub { return $expired || ProjectNameHelpers::cancelled($signal) ? 1 : 0 };
  $TIMED{ \%def } = sub { $phase = 'connect'; _limit($own, $connect); return $moved };

  my $unseen = $tells ? 0 : _pieces($fetchdef->{body});
  $phase = 'idle' if $unseen;
  my $first = !$unseen ? $connect : 0 < $idle ? $connect + $unseen * $idle : 0;
  my ($res, $err);
  my $ok = eval { alarmed($first, $own, sub { ($res, $err) = $send->(\%def) }); 1 };
  my $e = $@;
  if (!$ok || $expired) {
    cancel_body($res);
    die $e unless $ok;
    return (undef, $expired);
  }
  return ($res, $err) if defined $err || ref $res ne 'HASH' || ref $res->{stream} ne 'CODE'
    || 0 >= $idle;

  # The wrapper outlives the call inside the response the context holds, so
  # it holds its error rather than the context.
  my $stream = $res->{stream};
  my $cancel = _once($res->{cancel});
  $res->{cancel} = $cancel if ref $cancel eq 'CODE';
  my $stalled = timeout_error($ctx, 'idle', $idle);
  my $wait = { ring => sub { $expired //= $stalled; die $expired } };
  $res->{stream} = sub {
    die $expired if $expired;
    my $chunk;
    my $ok = eval { alarmed($idle, $wait, sub { $chunk = $stream->() }); 1 };
    my $e = $ok ? $expired : $@;
    eval { $cancel->() } if $expired && ref $cancel eq 'CODE';
    die $e if !$ok || $expired;
    return $chunk;
  };
  return ($res, $err);
}

# Where the alarm cannot be armed, the socket's own timeout stands in: the
# transport holds the exchange to `limits` on the fetch definition, and a
# socket wait it ends is the limit's own error. A fetch that ignores
# `limits` is held to neither, an upload's connect is held to its idle
# limit, and a download's idle limit is no finer than the reader's poll.
# (ProjectNameContext $ctx, HashRef $fetchdef, CodeRef $send, Any $connect, Any $idle, Bool $tells) -> (HashRef|undef, Any)
sub socket_timed_transfer {
  my ($ctx, $fetchdef, $send, $connect, $idle, $tells) = @_;
  my $phase = 'connect';
  my $expired = sub {
    my ($kind, $err) = @_;
    my $ms = 'connect' eq $kind ? $connect : $idle;
    return 0 < $ms && defined $err && !ref $err && $err =~ $SOCKET_TIMEOUT
      ? timeout_error($ctx, $kind, $ms) : undef;
  };
  my $moved = sub { $phase = 'idle'; return };
  my $tick = sub {
    my ($source) = @_;
    return sub { my $chunk = $source->(); $moved->(); return $chunk };
  };

  my %def = (%$fetchdef, $tells ? (moved => $moved) : (), limits => { connect => $connect, idle => $idle });
  $def{body} = $tick->($fetchdef->{body}) if ref $fetchdef->{body} eq 'CODE';
  $def{reopen} = sub { $tick->($fetchdef->{reopen}->()) } if ref $fetchdef->{reopen} eq 'CODE';
  $TIMED{ \%def } = sub { $phase = 'connect'; return $moved };

  my ($res, $err) = $send->(\%def);
  if (defined $err) {
    my $timeout = $expired->($phase, $err);
    return ($res, $err) unless $timeout;
    cancel_body($res);
    return (undef, $timeout);
  }
  return ($res, $err) if ref $res ne 'HASH' || ref $res->{stream} ne 'CODE' || 0 >= $idle;

  # Holds its error rather than the context, as the alarm path's wrapper does.
  my $stream = $res->{stream};
  my $cancel = _once($res->{cancel});
  $res->{cancel} = $cancel if ref $cancel eq 'CODE';
  my $idle_error = timeout_error($ctx, 'idle', $idle);
  my $stalled;
  $res->{stream} = sub {
    die $stalled if $stalled;
    my $chunk;
    return $chunk if eval { $chunk = $stream->(); 1 };
    my $e = $@;
    die $e if ref $e || $e !~ $SOCKET_TIMEOUT;
    $stalled = $idle_error;
    eval { $cancel->() } if ref $cancel eq 'CODE';
    die $stalled;
  };
  return ($res, $err);
}

1;
