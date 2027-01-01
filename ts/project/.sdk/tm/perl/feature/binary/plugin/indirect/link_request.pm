# ProjectName SDK binary feature: a request at a link's URL
#
# What the indirect plugin's calls and its upload sessions share: when a link
# ends, what must hold before its URL is asked, and what its answers say.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../../../../core/control.pm"));
require(Cwd::abs_path("$__dir/../../../../core/error.pm"));
require(Cwd::abs_path("$__dir/../../../../core/response.pm"));
require(Cwd::abs_path("$__dir/../../../../core/result.pm"));
require(Cwd::abs_path("$__dir/../../../../core/spec.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/fetcher.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/media.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/option.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/origin.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/plain.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/prepare_headers.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/result_body.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../../binary_session.pm"));


package ProjectNameBinaryLinkRequest;

# A number this large is a time, in milliseconds or seconds: a smaller one is
# how long the link lasts.
my $EPOCH_MS = 1e12;
my $EPOCH_S = 1e9;
# The last time that a date holds in every target, in milliseconds.
my $TIME_MAX = 8.64e15;

my $CLOCK = qr/(\d\d?):(\d\d)(?::(\d\d))?(\.\d+)?/;
my $OFFSET = qr/([+-]\d\d:?\d\d)/;
my $ISO_TIME = qr/\A(\d{4})-(\d\d)-(\d\d)(?:[T ]$CLOCK)? ?(?:Z|$OFFSET)?\z/i;
# A time as a header holds it, with the month by its name, and as C prints one.
my $HEADER_TIME = qr/\A(?:[a-z]+,? +)?(\d\d?)[ -]([a-z]{3})[a-z]*[ -](\d{4})(?: +$CLOCK)? *(?:GMT|UTC?|Z)? *$OFFSET?\z/i;
my $PRINTED_TIME = qr/\A(?:[a-z]+,? +)?([a-z]{3})[a-z]* +(\d\d?),? +$CLOCK +(\d{4})\z/i;
my @MONTHS = qw(jan feb mar apr may jun jul aug sep oct nov dec);

# What a URL does not hold as it is. Each goes percent-encoded, as a browser
# sends most of them; a bracket stands in a host and in a query as it is.
my $LOOSE = qr/[^!#-;=?-\[\]_a-z~]|%(?![0-9a-f]{2})/i;
my $URL_PARTS = qr{\A((?:[a-z][a-z0-9+.-]*:)?(?:[/\\]{2}[^/\\?#]*)?)([^?#]*)([^#]*)(.*)\z}si;
my $HOST = qr{(?:\[[0-9a-f:.]+\]|[^\x00-\x20\x7f-\xff\[\]"<>%^`{|}:@/?\\]+)}i;

my $PREFIX = 'ProjectNameSDK: direct: ';

sub iso_time {
  my ($at) = @_;
  $at = int $at;
  my $part = $at % 1000;
  my ($sec, $min, $hour, $day, $month, $year) = gmtime(($at - $part) / 1000);
  return sprintf('%04d-%02d-%02dT%02d:%02d:%02d.%03dZ', $year + 1900, $month + 1, $day, $hour, $min, $sec, $part);
}

# (Any $given) -> HashRef, each value as text under its name in small letters
sub header_texts {
  my ($given) = @_;
  my $map = defined $given ? ProjectNameUtilities::name_map($given) || {} : {};
  return { map { (lc $_ => ProjectNameHelpers::wire_text($map->{$_})) }
    grep { ProjectNameHelpers::given($map->{$_}) } sort keys %$map };
}

# A URL as it goes out, on its own or relative to a base. Undef for what is no
# URL, so for a relative one without a base.
# (Any $url, Str|undef $base) -> Str|undef
sub parsed {
  my ($url, $base) = @_;
  return undef if !defined $url || ref $url;
  my $text = ProjectNameHelpers::as_text("$url");
  utf8::encode($text) if utf8::is_utf8($text);
  $text =~ s/\A[\x00-\x20]+|[\x00-\x20]+\z//g;
  $text =~ tr/\t\r\n//d;
  my ($origin, $path, $query, $fragment) = $text =~ $URL_PARTS;
  tr{\\}{/} for $origin, $path;
  s/($LOOSE)/sprintf '%%%02X', ord $1/ge for $path, $query, $fragment;
  $path =~ s/([\[\]])/sprintf '%%%02X', ord $1/ge;
  $query =~ s/'/%27/g;
  $text = "$origin$path$query";
  $text = defined $base ? ProjectNameUtilities::resolve_location($base, $text) : undef if $origin !~ /:/;
  return undef unless defined $text;
  my ($scheme, $user, $host, $port, $rest) = $text =~ m{\A([a-z][a-z0-9+.-]*)://([^/?]*@)?($HOST)(?::(\d*))?([/?].*)?\z}si;
  $scheme = lc($scheme // '');
  return "$text$fragment" if '' ne $scheme && 'http' ne $scheme && 'https' ne $scheme;
  return $text =~ /\Ahttps?:/i ? undef : "$text$fragment" if '' eq $scheme;
  $port = '' if !defined $port || $port eq ('https' eq $scheme ? 443 : 80);
  return undef if '' ne $port && 65535 < $port;
  $rest = '/' . ($rest // '') if ($rest // '') !~ m{\A/};
  return "$scheme://" . ($user // '') . lc($host) . ('' eq $port ? '' : ":$port") . "$rest$fragment";
}

# When a link ends: at a time, one without an offset taken as UTC, or after
# a number of seconds from now. Undef where the text is neither, or is a time
# that no date holds.
# (Any $stated) -> HashRef|undef
sub end_of {
  my ($stated) = @_;
  my $text = ProjectNameHelpers::wire_text($stated);
  $text =~ s/\A\s+|\s+\z//g;
  my $count = $text =~ /\A\d+(?:\.\d+)?\z/ ? 0 + $text : undef;
  return { at => ProjectNameHelpers::now_ms() + int(1000 * $count), lasting => 1 }
    if defined $count && $count < $EPOCH_S;
  my $at = defined $count ? ($EPOCH_MS <= $count ? $count : 1000 * $count) : _time_of($text);
  return !defined $at || $TIME_MAX < abs $at ? undef : { at => int $at, lasting => 0 };
}

# A time in ISO 8601, or as a header or C writes one.
# (Str $text) -> Num|undef
sub _time_of {
  my ($text) = @_;
  my ($year, $month, $day, $hour, $min, $sec, $part, $offset);
  if ($text =~ $ISO_TIME) {
    ($year, $month, $day, $hour, $min, $sec, $part, $offset) = ($1, $2, $3, $4, $5, $6, $7, $8);
  }
  elsif ($text =~ $HEADER_TIME) {
    ($day, $month, $year, $hour, $min, $sec, $part, $offset) = ($1, $2, $3, $4, $5, $6, $7, $8);
  }
  elsif ($text =~ $PRINTED_TIME) {
    ($month, $day, $hour, $min, $sec, $part, $year) = ($1, $2, $3, $4, $5, $6, $7);
  }
  return undef unless defined $year;
  ($month) = map { $_ + 1 } grep { $MONTHS[$_] eq lc $month } 0 .. 11 unless $month =~ /\d/;
  my $days = defined $month ? _days($year, $month, $day) : undef;
  $_ //= 0 for $hour, $min, $sec, $part;
  return undef if !defined $days || 24 < $hour || 59 < $min || 59 < $sec || (24 == $hour && 0 < $min + $sec + $part);
  my ($sign, $ahead, $past) = ($offset // '') =~ /\A([+-])(\d\d):?(\d\d)\z/;
  my $east = defined $sign ? ('-' eq $sign ? -60 : 60) * (60 * $ahead + $past) : 0;
  return 1000 * (86400 * $days + 3600 * $hour + 60 * $min + $sec - $east) + int(1000 * $part);
}

# The days from 1970 to a date, or undef where its month lacks the day.
sub _days {
  my ($year, $month, $day) = @_;
  my $leap = 0 == $year % 4 && (0 != $year % 100 || 0 == $year % 400);
  my @length = (31, $leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31);
  return undef if $month < 1 || 12 < $month || $day < 1 || $length[$month - 1] < $day;
  my $before = $year - 1;
  my $days = 365 * $before + int($before / 4) - int($before / 100) + int($before / 400) + $day;
  $days += $length[$_] for 0 .. $month - 2;
  return $days - 719163;
}

# What must hold before a request goes to a link's URL. `$unfit` is what the
# call itself has against the link.
sub admit {
  my ($ctx, $link, $method, $unfit) = @_;
  my $url = $link->{url};
  ProjectNameUtilities::register_capability($ctx, $url);
  ProjectNameUtilities::register_stated($ctx, $link->{headers});
  ProjectNameUtilities::register_stated($ctx, $link->{form}{fields}) if $link->{form};

  my $why = ProjectNameUtilities::link_refusal($ctx, $link->{from}, $url) // $unfit;
  die $ctx->make_error('binary_link_refused', "The file transfer does not use its link: $why.") if defined $why;
  my $allowed = ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{allowmethod});
  # A HEAD asks for less than the GET does.
  unless (ProjectNameOption::allows($allowed, $method)
    || ('HEAD' eq $method && ProjectNameOption::allows($allowed, 'GET'))) {
    my $option = $ProjectNameOption::OPTION{'allow.method'};
    die $ctx->make_error('spec_method_allow', "Method \"$method\" not allowed by SDK option $option->{path} value: \""
      . ProjectNameOption::listed(ProjectNameOption::option($ctx, $option)) . '"');
  }
  cancelled($ctx);
  return;
}

sub cancelled {
  my ($ctx) = @_;
  die $ctx->make_error('request_aborted', "request: aborted by the caller's signal")
    if ProjectNameHelpers::cancelled($ctx->{ctrl}{signal});
  return;
}

# Sends the request as direct() would to one of the API's origins, and bare to
# any other.
# (ProjectNameContext $ctx, HashRef $link, HashRef $given) -> (HashRef|undef, Any)
sub ask {
  my ($ctx, $link, $given) = @_;
  return ProjectNameUtilities::api_origin($ctx, $link->{url}, $link->{fact}) ? _own($ctx, $link->{url}, $given)
    : ProjectNameUtilities::bare_request($ctx, $link->{url}, $given);
}

# The secrets feature places a credential at the transport, so nothing is
# resolved for it here.
sub _own {
  my ($ctx, $url, $given) = @_;
  my $utility = $ctx->{utility};
  my $transfer = $given->{transfer};
  my ($origin, $path) = $url =~ m{\A([^:]*://[^/?#]*)([^#]*)};
  my $made = $utility->{make_context}->({ opname => 'direct',
    ctrl => { headers => $ctx->{ctrl}{headers}, signal => $ctx->{ctrl}{signal} } }, $ctx->{client}->get_root_ctx);
  $made->{out}{direct} = { path => $path, headers => $given->{headers} };
  my $sent = $utility->{prepare_headers}->($made);
  ProjectNameUtilities::drop_headers($sent, ProjectNameBinarySession::key_header($ctx));
  $sent->{accept} = $transfer->{media}
    if 'read' eq $transfer->{direction} && '' eq ProjectNameUtilities::header_value($sent, 'accept');
  $made->{spec} = ProjectNameSpec->new({ base => $origin, path => $path, followed => 1,
    method => $given->{method}, headers => $sent, step => 'start' });
  my (undef, $err) = $utility->{prepare_auth}->($made);
  die thrown($err) if defined $err;
  (my $fetchdef, $err) = $utility->{make_fetch_def}->($made);
  die thrown($err) if defined $err;
  my $headers = { %{ $fetchdef->{headers} } };
  ProjectNameUtilities::drop_headers($headers, keys %{ $given->{headers} });
  $transfer->{names} = [ProjectNameUtilities::own_names($made)];
  return $utility->{fetcher}->($ctx, $fetchdef->{url},
    { %$fetchdef, %$given, headers => { %$headers, %{ $given->{headers} } } });
}

# A transport may say what failed as text alone.
sub thrown {
  my ($err) = @_;
  return ref $err ? $err : "$err\n";
}

# A transport's answer, or what it failed with raised. The transport runs to
# its end, so a call cancelled meanwhile is cancelled whatever it answered.
# (ProjectNameContext $ctx, Any $fetched, Any $err) -> ProjectNameResponse
sub answered {
  my ($ctx, $fetched, $err) = @_;
  if (ProjectNameHelpers::cancelled($ctx->{ctrl}{signal}) || defined $err) {
    ProjectNameUtilities::cancel_body($fetched);
    cancelled($ctx);
    die thrown($err);
  }
  die $ctx->make_error('request_no_response', 'response: undefined') unless defined $fetched;
  die $ctx->make_error('request_invalid_response', 'response: invalid type')
    unless Voxgig::Struct::ismap($fetched);
  return ProjectNameResponse->new($fetched);
}

# The call's result takes an answer without its body, which is the far end's.
sub noted {
  my ($ctx, $link, $response) = @_;
  ProjectNameUtilities::register_location($ctx, $link->{url}, { headers => $response->{headers} });
  my $result = $ctx->{result};
  @$result{qw(status status_text)} = @$response{qw(status status_text)};
  $ctx->{response} = ProjectNameResponse->new({ status => $response->{status},
    statusText => $response->{status_text}, headers => $response->{headers} });
  return;
}

# The error for a far end's refusal, with its status and the start of its text.
sub failed {
  my ($ctx, $response, $what, $code) = @_;
  my $err = $ctx->make_error($code // 'binary_link_failed',
    "$what (" . ProjectNameUtilities::answer_detail($ctx, $response) . ').');
  $err->{status} = $response->{status};
  return $err;
}

sub direct_allowed {
  my ($root) = @_;
  my $client = $root->{client};
  die ProjectNameError->new('direct_allow', $client->_op_denied('direct')->{err}, $root)
    unless $client->_op_allowed('direct');
  return;
}

# Runs a call that is no operation, so that has no hooks, and gives its
# failure as direct() does.
# (ProjectNameContext $root, HashRef|undef $ctrl, HashRef $transfer, CodeRef $work) -> ()
sub hookless {
  my ($root, $ctrl, $transfer, $work) = @_;
  my $utility = $root->{utility};
  my $ctx = $utility->{make_context}->({ opname => 'direct',
    ctrl => { %{ $ctrl || {} }, transfer => $transfer } }, $root);
  $ctx->{result} = ProjectNameResult->new({});
  $transfer->{via} = 'link';
  if (eval { $work->($ctx); 1 }) {
    $ctx->{result}{ok} = 1;
    return;
  }
  my $err = $@;
  $err = ProjectNameError->new('', "$err" =~ s/\s+\z//r, $ctx)
    unless Scalar::Util::blessed($err) && $err->isa('ProjectNameError');
  $err->{msg} = $PREFIX . $err->{msg} unless 0 == index($err->{msg}, $PREFIX);
  $err->{status} = $ctx->{result}{status};
  $err = $utility->{clean}->($ctx, $err);
  ProjectNameControl::failed($ctx->{ctrl}, $err);
  die $err unless defined $ctx->{ctrl}{throw_err} && !$ctx->{ctrl}{throw_err};
  return;
}

1;
