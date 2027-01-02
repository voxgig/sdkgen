# ProjectName SDK utility: media

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Hash::Util::FieldHash ();
use Scalar::Util ();
use Time::Local ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/plain.pm"));

# The media types a point declares: `response` (the model's `rs`) for the
# Accept header, and `body` (the model's `rb`) for the request body.
package ProjectNameUtilities;

# The data key holding a raw request body. Like `$action`, it can never be a
# declared argument name.
our $RAW_BODY = '$body';

my @MONTHS = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);

# A body's text as the JSON parser takes it, without a byte-order mark at its
# start, be the text bytes or characters.
# (Str $text) -> Str
sub json_text {
  my ($text) = @_;
  $text =~ s/\A(?:\xEF\xBB\xBF|\x{FEFF})//;
  return $text;
}

# Whether a json is still to give what its text holds, by the json.
Hash::Util::FieldHash::fieldhash(my %GIVES);

# The json of an answer whose text its transport has read already.
# (Str|undef $text, Any $value) -> CodeRef
sub text_json {
  my ($text, $value) = @_;
  my $unread = defined $text;
  my $json = sub { $unread = 0; return $value };
  $GIVES{$json} = sub { return $unread && $text eq $_[0] };
  return $json;
}

# Whether a reading of an answer's text would give what its json is to give.
# One who took that value may have changed it, so not once it is taken.
# (HashRef $res) -> Bool
sub gives_text {
  my ($res) = @_;
  my $gives = ref $res->{json} ? $GIVES{$res->{json}} : undef;
  return $gives && defined $res->{body} && !ref $res->{body} && $gives->($res->{body}) ? 1 : 0;
}

# (Any $media) -> Bool
sub is_json_media {
  my ($media) = @_;
  my ($m) = split /;/, (defined $media && !ref $media ? "$media" : '');
  $m = lc(defined $m ? $m : '');
  $m =~ s/^\s+|\s+$//g;
  return 'application/json' eq $m || 'text/json' eq $m || $m =~ /\+json\z/;
}

# Text is no declared type, text/*, or a structured text format.
# (Any $type) -> Bool
sub is_text_media {
  my ($type) = @_;
  my ($media) = split /;/, (defined $type && !ref $type ? "$type" : ''), 2;
  $media = lc(defined $media ? $media : '');
  $media =~ s/^\s+|\s+$//g;
  return 1 if !length $media || $media =~ m{^text/};
  return $media =~ /json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql/ ? 1 : 0;
}

# A response whose body is bytes: by the model, or by the type it declares.
# (HashRef|undef $point, Any $type) -> Bool
sub is_binary_response {
  my ($point, $type) = @_;
  my $response = ProjectNameHelpers::gp($point, 'response');
  return 1 if ProjectNameHelpers::is_true(ProjectNameHelpers::gp($response, 'binary'));
  return is_text_media($type) ? 0 : 1;
}

# Whether an answer has a body to read. An undef one is no content; one left out
# is read by the answer's json, unless its status or its length says none.
# (HashRef $res) -> Bool
sub has_body {
  my ($res) = @_;
  return ProjectNameHelpers::rb_truthy($res->{body}) if exists $res->{body};
  return 0 if ($res->{status} // '') =~ /\A(?:204|304)\z/;
  return '0' ne header_value($res->{headers}, 'content-length') ? 1 : 0;
}

# A header's value, from a map in any spelling.
# (HashRef|undef $headers, Str $name) -> Str
sub header_value {
  my ($headers, $name) = @_;
  return '' unless Voxgig::Struct::ismap($headers);
  for my $k (keys %$headers) {
    next unless lc("$k") eq $name;
    return defined $headers->{$k} ? "$headers->{$k}" : '';
  }
  return '';
}

# A server's event stream: text, and no record. A 204 or a 304 has no body.
# (Int $status, HashRef|undef $headers) -> Bool
sub is_event_stream {
  my ($status, $headers) = @_;
  return 400 > $status && 204 != $status && 304 != $status
    && header_value($headers, 'content-type') =~ m{\A\s*text/event-stream\s*(?:;|\z)}i ? 1 : 0;
}

our $MAX_SAFE = 9007199254740991;

# Digits within 2^53 - 1, compared as text so a long one never becomes a
# float first.
# (Str $text) -> Int|undef
sub safe_digits {
  my ($text) = @_;
  return 0 unless defined $text && !ref $text && "$text" =~ /\A\d+\z/;
  (my $bare = "$text") =~ s/\A0+(?=\d)//;
  return length($bare) < 16 || (16 == length($bare) && $bare le "$MAX_SAFE") ? 1 : 0;
}

# A numeric header: its number when all digits; undef when not (undeclared);
# with the second answer true when the digits do not fit.
# (HashRef $headers, Str $name) -> Int|undef
sub header_integer {
  my ($headers, $name) = @_;
  my $text = header_value($headers, $name);
  $text =~ s/\A\s+|\s+\z//g;
  return (undef, 0) unless $text =~ /\A\d+\z/;
  return safe_digits($text) ? (0 + $text, 0) : (undef, 1);
}

# Stands for digits that do not fit a safe integer.
our $UNFIT = 'unfit';

# (HashRef $headers, Str $name) -> Int|Str|undef, $UNFIT for digits that do not fit
sub stated_integer {
  my ($number, $unfit) = header_integer(@_);
  return $unfit ? $UNFIT : $number;
}

# RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else undef.
# (Str $value, Int $now) -> Int|undef
sub retry_after_ms {
  my ($value, $now) = @_;
  (my $s = $value) =~ s/\A[ \t]+|[ \t]+\z//g;
  return $s * 1000 if $s =~ /\A[0-9]+\z/;
  my @m = $s =~ /\A(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) ([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT\z/;
  return undef unless @m;
  my ($month) = grep { $MONTHS[$_] eq $m[1] } 0 .. 11;
  my ($day, $year, $hour, $min, $sec) = map { 0 + $_ } @m[0, 2, 3, 4, 5];
  return undef if !defined $month || $day < 1 || $day > 31 || $hour > 23 || $min > 59 || $sec > 60;
  my $at = eval { Time::Local::timegm($sec > 59 ? 59 : $sec, $min, $hour, $day, $month, $year) };
  return undef unless defined $at;
  $at = ($at + ($sec > 59 ? 1 : 0)) * 1000;
  return $at > $now ? $at - $now : 0;
}

# Every response type a point declares, in model order.
# (HashRef|undef $point) -> ArrayRef[Str]
sub declared_media {
  my ($point) = @_;
  my $res = ProjectNameHelpers::gp($point, 'response');
  my $media = ProjectNameHelpers::gp($res, 'media');
  my @types = (defined $media && !ref $media && '' ne $media) ? ($media) : ();
  my $alts = ProjectNameHelpers::gp($res, 'alternatives');
  for my $alt (ref $alts eq 'ARRAY' ? @$alts : ()) {
    my $m = ProjectNameHelpers::gp($alt, 'media');
    push @types, $m if defined $m && !ref $m && '' ne $m;
  }
  return @types;
}

# The declared type a call names with ctrl.accept, in its declared spelling.
# (HashRef|undef $point, Str $accept) -> Str|undef
sub chosen_media {
  my ($point, $accept) = @_;
  my $want = lc($accept // '');
  $want =~ s/^\s+|\s+$//g;
  for my $media (declared_media($point)) {
    return $media if $want eq lc $media;
  }
  return undef;
}

# The declared JSON type alone, else every declared type in the model's
# order; undef when no success response declares a body.
# (HashRef|undef $point) -> Str|undef
sub accept_of {
  my ($point) = @_;
  my $res = ProjectNameHelpers::gp($point, 'response');
  my $media = ProjectNameHelpers::gp($res, 'media');
  return undef unless defined $media && !ref $media && '' ne $media;
  my $kind = ProjectNameHelpers::gp($res, 'kind');
  return $media if defined $kind && 'json' eq $kind;
  my @types = ($media);
  my $alts = ProjectNameHelpers::gp($res, 'alternatives');
  for my $alt (ref $alts eq 'ARRAY' ? @$alts : ()) {
    my $m = ProjectNameHelpers::gp($alt, 'media');
    push @types, $m if defined $m && !ref $m && '' ne $m;
  }
  return join(', ', @types);
}

# (HashRef|undef $point) -> Bool
sub is_raw_request {
  my ($point) = @_;
  my $kind = ProjectNameHelpers::gp(ProjectNameHelpers::gp($point, 'body'), 'kind');
  return defined $kind && 'raw' eq $kind;
}

# (HashRef|undef $point) -> Bool
sub is_json_request {
  my ($point) = @_;
  my $kind = ProjectNameHelpers::gp(ProjectNameHelpers::gp($point, 'body'), 'kind');
  return defined $kind && 'json' eq $kind;
}

# A stream goes as given. On a point that declares no JSON body so do text, an
# object that is text among it, and a body of a type JSON has no form for: the
# transport decides. Anything else is JSON; the second answer says what cannot be.
# (HashRef|undef $point, Any $body) -> (Any, Str|undef)
sub request_body {
  my ($point, $body) = @_;
  return ($body, undef) if 'CODE' eq ref $body || is_stream_value($body);
  my $form = 'HASH' eq ref $body || 'ARRAY' eq ref $body ? $body : plain($body, 1);
  return json_body($form) if is_json_request($point);
  return ($form, undef) if is_body_text($body, $form);
  return unknown_body($form) ? ($body, undef) : json_body($form);
}

sub _has_header {
  my ($headers, $name) = @_;
  return scalar grep { lc $_ eq $name } keys %$headers;
}

# A caller's accept wins. A declared request type replaces each JSON
# content-type, the SDK default, and leaves any other the caller set.
# (HashRef|undef $point, HashRef $headers) -> HashRef
sub media_headers {
  my ($point, $headers) = @_;
  my $accept = accept_of($point);
  $headers->{accept} = $accept if defined $accept && !_has_header($headers, 'accept');

  my $body = ProjectNameHelpers::gp($point, 'body');
  my $kind = ProjectNameHelpers::gp($body, 'kind');
  my $media = ProjectNameHelpers::gp($body, 'media');
  if (defined $kind && ('raw' eq $kind || 'json' eq $kind)
    && defined $media && !ref $media && '' ne $media) {
    delete $headers->{$_}
      for grep { 'content-type' eq lc $_ && is_json_media($headers->{$_}) } keys %$headers;
    $headers->{'content-type'} = $media unless _has_header($headers, 'content-type');
  }

  return $headers;
}

# A stream as a coderef that answers its next chunk, undef at the end; undef for
# a value that is none.
# (Any $body) -> CodeRef|undef
sub chunk_reader {
  my ($body) = @_;
  return $body if ref $body eq 'CODE';
  if (ref $body && Scalar::Util::openhandle($body)) {
    binmode($body);
    return sub { my $n = read($body, my $chunk, 65536); $n ? $chunk : undef };
  }
  return undef unless Scalar::Util::blessed($body) && $body->can('read');
  return sub { my $n = $body->read(my $chunk, 65536); $n ? $chunk : undef };
}

# A caller's bare stream, read whole, but undef once past `max` bytes, read no
# further.
# (Any $next, Int $max) -> Str|undef
sub read_within {
  my ($next, $max) = @_;
  my $out = '';
  while (defined(my $chunk = $next->())) {
    utf8::encode($chunk) if utf8::is_utf8($chunk);
    $out .= $chunk;
    return undef if defined $max && $max < length $out;
  }
  return $out;
}

1;
