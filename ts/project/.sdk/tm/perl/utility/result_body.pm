# ProjectName SDK utility: result_body

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../schema.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/binary.pm"));
require(Cwd::abs_path("$__dir/option.pm"));
require(Cwd::abs_path("$__dir/transfer.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# What an error answer to a file point is read to.
our $ERROR_BODY_MAX = 65536;

$REGISTRY{result_body} = sub {
  my ($ctx) = @_;
  my $response = $ctx->{response};
  my $result = $ctx->{result};
  my $codec = $ctx->{utility} ? $ctx->{utility}{codec} : undef;
  my $raw = ref $codec eq 'HASH' ? $codec->{raw} : undef;
  my $kind = ProjectNameHelpers::gpath($ctx->{point}, 'response.kind');
  if ($result && $response && ref $raw eq 'CODE' && defined $kind && 'raw' eq $kind
    && !$result->{err} && !$response->{err} && ($result->{status} // 0) < 400) {
    my $err = $raw->($ctx);
    $result->{err} = $err if $err;
    return $result;
  }
  # An error answer to a file point is read to a bound, the rest cancelled.
  if ($result && $response && !$response->{err} && 400 <= ($result->{status} // 0)
    && ProjectNameHelpers::is_true(ProjectNameHelpers::gpath($ctx->{point}, 'response.binary'))
    && ref $response->{stream} eq 'CODE') {
    my $text = bounded_text($response, $ERROR_BODY_MAX);
    # A body that is not JSON is no record; the parser's own complaint about
    # it is not the caller's to read.
    my $parsed = $text =~ /\S/
      ? eval { local $SIG{__WARN__} = sub { }; Voxgig::Struct::parse_json(json_text($text)) } : undef;
    $result->{body} = $parsed if defined $parsed;
    return $result;
  }
  if ($result && $response && !$result->{err} && defined($response->{stream} // $response->{body})
    && _is_event_answer($ctx, $result->{status}, $response->{headers})) {
    my $read = eval { $result->{err} = _read_events($ctx, $response, $result); 1 };
    $result->{err} = _read_error($ctx, $result->{status}, $result->{headers}, $@) unless $read;
    return $result;
  }
  my $sent = $ctx->{spec} ? $ctx->{spec}{headers} : undef;
  my $read = 1;
  if ($result && $response && $response->{json_func}
    && ($response->{json_only} || ProjectNameHelpers::rb_truthy($response->{body}))) {
    $read = eval { $result->{body} = $response->{json_func}->(); 1 };
    $result->{err} = body_error($ctx, $result->{status}, $result->{headers}, $sent, $result->{err}, $@)
      unless $read;
  }
  elsif ($result && $response && $result->{err}) {
    cancel_body($response);
  }
  if ($result && $response && defined $response->{body} && !ref $response->{body}) {
    $result->{text} = $response->{body};
  }
  if ($result && $response && $response->{unreadable} && $read) {
    $result->{err} = unreadable_body($ctx, $result->{status}, $result->{headers},
      $response->{body}, $sent, $result->{err});
  }
  return $result;
};

# An event stream where the model gives JSON. A list keeps its error: a stream
# is no list of records.
sub _is_event_answer {
  my ($ctx, $status, $headers) = @_;
  my $op = ref $ctx->{op} ? $ctx->{op}{name} : undef;
  return 0 if 'list' eq ($op // '')
    || 'raw' eq (ProjectNameHelpers::gpath($ctx->{point}, 'response.kind') // '');
  return is_event_stream($status // 0, $headers);
}

# An event stream's text as the record. JSON sent under this type is read as
# JSON. A stream is read once, so its text comes first. Answers the refusal.
sub _read_events {
  my ($ctx, $response, $result) = @_;
  # The parser's own complaint about a stream is not the caller's to read.
  my $parsed = sub {
    my ($read) = @_;
    my $data = eval { local $SIG{__WARN__} = sub { }; $read->() };
    my $err = $@;
    return (Voxgig::Struct::is_jnull($data) ? undef : $data, $err);
  };
  my ($text, $err);
  if (!defined $response->{stream} && $response->{json_func}) {
    ($result->{body}, $err) = $parsed->($response->{json_func});
    return _read_error($ctx, @{$response}{qw(status headers)}, $err) if $err && !_is_json_error($err);
    $text = $response->{body} if defined $result->{body} && !ref $response->{body};
  }
  if (!defined $result->{body}) {
    ($text, $err) = read_text($ctx, $response);
    return $err if $err;
    ($result->{body}) = $parsed->(sub { Voxgig::Struct::parse_json(json_text($text)) }) if $text =~ /\S/;
    $result->{body} = { $ProjectNameUtilities::RAW_BODY => $text } unless defined $result->{body};
  }
  $result->{text} = $text;
  return undef;
}

# Whether the record is an event stream's text, which no response transform
# reads.
# (ProjectNameContext $ctx) -> Bool
sub is_event_record {
  my ($ctx) = @_;
  my ($response, $result) = @{$ctx}{qw(response result)};
  my $text = Voxgig::Struct::ismap($result->{body}) ? $result->{body}{$ProjectNameUtilities::RAW_BODY} : undef;
  return defined $text && !ref $text && $response
    && _is_event_answer($ctx, $result->{status}, $response->{headers}) ? 1 : 0;
}

# The whole body as text, within the bound: (text, undef) or (undef, refusal).
# (ProjectNameContext $ctx, ProjectNameResponse|undef $response) -> (Str|undef, ProjectNameError|undef)
sub read_text {
  my ($ctx, $response) = @_;
  my ($bytes, $err) = read_bounded($ctx, $response, max_buffer($ctx), 'response_too_large');
  return $err ? (undef, _read_error($ctx, @{$response}{qw(status headers)}, $err)) : (body_text($bytes), undef);
}

# (Str $bytes) -> Str
sub body_text {
  my ($bytes) = @_;
  utf8::decode($bytes);
  return $bytes;
}

my $CHUNK = 65536;

# (ProjectNameContext $ctx) -> Int
sub max_buffer {
  my ($ctx) = @_;
  my $entry = $ProjectNameOption::OPTION{'limit.buffer'};
  return numeric_option(ProjectNameOption::option($ctx, $entry),
    numeric_option(ProjectNameOption::walk(ProjectNameSchema::optspec(), $entry->{path}), 16777216));
}

# The most bytes a transport reads of an answer that is text: one past the
# bound, by which it is refused, and none where it states a length past it.
# Undef for an answer that is read whole, as each one to a raw request is.
# (ProjectNameContext $ctx, Int $status, HashRef $headers) -> Int|undef
sub text_bound {
  my ($ctx, $status, $headers) = @_;
  my $raw = 'raw' eq (ProjectNameHelpers::gpath($ctx->{point}, 'response.kind') // '');
  my $text = $raw
    ? $status < 400 && !ProjectNameHelpers::is_true(ProjectNameHelpers::gpath($ctx->{point}, 'response.binary'))
    : !$ctx->{out}{direct} && _is_event_answer($ctx, $status, $headers);
  return undef unless $text;
  my ($length, $unfit) = header_integer($headers, 'content-length');
  my $max = max_buffer($ctx);
  return $unfit || (defined $length && $max < $length) ? 0 : $max + 1;
}

sub _too_large {
  my ($ctx, $code, $max, $declared) = @_;
  return $ctx->make_error($code, 'response: body ' . (defined $declared
    ? "of $declared bytes exceeds" : 'is longer than') . ' '
    . $ProjectNameOption::OPTION{'limit.buffer'}{path} . " ($max bytes)");
}

sub _close_body {
  my ($body, $response) = @_;
  close($body) if ref $body && Scalar::Util::openhandle($body);
  $response->{cancel}->()
    if 'HASH' eq (Scalar::Util::reftype($response) // '') && ref $response->{cancel} eq 'CODE';
  return;
}

# The whole body, refused past the bound: by its declared length before a
# byte is read, else by the count as it arrives. A file is held to its
# declared length as well, and a failed read of it is the SDK's. A body is a
# string, a filehandle, or a coderef answering the next chunk and undef at
# the end. Answers (bytes, undef) or (undef, error).
# (ProjectNameContext $ctx, ProjectNameResponse|undef $response, Int $max, Str $code, Bool $file) -> (Str|undef, ProjectNameError|undef)
sub read_bounded {
  my ($ctx, $response, $max, $code, $file) = @_;
  my $body = defined $response->{stream} ? $response->{stream} : $response->{body};
  my ($length, $unfit) = header_integer($response->{headers}, 'content-length');

  if ($unfit || (defined $length && $max < $length)) {
    _close_body($body, $response);
    return (undef, _too_large($ctx, $code, $max, $length));
  }

  my $next;
  if (ref $body eq 'CODE') {
    $next = $body;
  }
  elsif (ref $body && Scalar::Util::openhandle($body)) {
    binmode($body);
    $next = sub {
      my $n = read($body, my $chunk, $CHUNK);
      return $n ? $chunk : undef;
    };
  }
  else {
    my $whole = defined $body && !ref $body ? $body : '';
    $next = sub { my $c = $whole; $whole = undef; return $c };
  }

  my $out = '';
  while (1) {
    my $chunk = eval { $next->() };
    if (my $err = $@) {
      _close_body($body, $response);
      return (undef, $file ? body_failure($ctx, $err, length $out, $length) : $err);
    }
    last unless defined $chunk;
    $out .= ProjectNameBinary::to_bytes($chunk);
    my $over = $max < length $out ? _too_large($ctx, $code, $max)
      : $file ? length_failure($ctx, length $out, $length, 0) : undef;
    if ($over) {
      _close_body($body, $response);
      return (undef, $over);
    }
  }
  my $short = $file ? length_failure($ctx, length $out, $length, 1) : undef;
  return $short ? (undef, $short) : ($out, undef);
}

use constant BODY_PREVIEW_LENGTH => 160;

# A body's first `$max` bytes; the rest is never read, nor anything after a read
# that fails.
# (HashRef $response, Int $max) -> Str
sub bounded_text {
  my ($response, $max) = @_;
  my $whole = $response->{stream} // $response->{body};
  my $next = chunk_reader($whole) // sub { my $body = ref $whole ? undef : $whole; $whole = undef; $body };
  my $text = '';
  while (length $text < $max) {
    my $chunk = eval { $next->() };
    last unless defined $chunk;
    $text .= ProjectNameBinary::to_bytes($chunk);
  }
  cancel_body($response);
  return substr($text, 0, $max);
}

# What an answer that carries no file says of it: the start of a text body, and
# none of any other.
# (ProjectNameContext $ctx, HashRef $response) -> Str
sub answer_detail {
  my ($ctx, $response) = @_;
  my $type = header_value($response->{headers}, 'content-type');
  my $quoted = !is_binary_response(undef, $type);
  my $text = $quoted ? _body_preview($ctx, bounded_text($response, $ERROR_BODY_MAX)) : '';
  cancel_body($response) unless $quoted;
  return 'HTTP ' . ($response->{status} // -1) . ', content-type ' . ('' eq $type ? 'none' : $type)
    . ('' eq $text ? '' : ", body: $text");
}

# A body that is not JSON. An HTTP failure keeps its own error, with the
# response described; otherwise the code tells a wrong content type from
# malformed JSON.
# (ProjectNameContext $ctx, Int $status, HashRef|undef $headers, Any $text, Any $sent, Any $failed) -> Any
sub unreadable_body {
  my ($ctx, $status, $headers, $text, $sent, $failed) = @_;
  my $type = header_value($headers, 'content-type');
  my $agent = $ctx->{utility}{clean}->($ctx, header_value($sent, 'user-agent'));
  $agent = 'transport default' unless defined $agent && length $agent;
  my $detail = 'HTTP ' . (defined $status ? $status : -1) . ', content-type '
    . (length $type ? $type : 'none') . ", user-agent $agent";
  # Only text is quoted: bytes are a file's, by the model or by their type.
  $detail .= ', body: ' . _body_preview($ctx, $text)
    if defined $text && !is_binary_response($ctx->{point}, $type);

  if (defined $failed) {
    if (Scalar::Util::blessed($failed) && 'HASH' eq Scalar::Util::reftype($failed)
      && exists $failed->{msg}) {
      $failed->{msg} .= " ($detail)";
      return $failed;
    }
    return "$failed ($detail)";
  }

  if (!length $type || $type =~ /json/i) {
    return $ctx->make_error('response_json_invalid',
      "response: body is not valid JSON ($detail)");
  }
  return $ctx->make_error('response_content_type',
    "response: expected JSON, got $type ($detail)");
}

# What a transport's json died with, as a call reports it. A JSON parser dies
# with text, which names JSON or the place it stopped at.
# (ProjectNameContext $ctx, Int $status, HashRef|undef $headers, Any $sent, Any $failed, Any $err) -> Any
sub body_error {
  my ($ctx, $status, $headers, $sent, $failed, $err) = @_;
  return unreadable_body($ctx, $status, $headers, undef, $sent, $failed) if _is_json_error($err);
  return $failed // _read_error($ctx, $status, $headers, $err);
}

sub _is_json_error {
  my ($err) = @_;
  return !ref $err && $err =~ /\bJSON\b|\bat character offset \d/;
}

# A body that stopped before its end, named by the failure's kind alone: its
# message can carry a value.
sub _read_error {
  my ($ctx, $status, $headers, $err) = @_;
  my $kind = Scalar::Util::blessed($err);
  return $err if defined $kind && $err->isa('ProjectNameError');
  return $ctx->make_error('request_aborted', "request: aborted by the caller's signal")
    if ProjectNameHelpers::cancelled($ctx->{ctrl} && $ctx->{ctrl}{signal});
  my $type = header_value($headers, 'content-type');
  my $out = $ctx->make_error('response_body_read', 'response: body could not be read'
    . (defined $kind ? " ($kind)" : '') . ' (HTTP ' . (defined $status ? $status : -1)
    . ', content-type ' . (length $type ? $type : 'none') . ')');
  $out->cause($err);
  return $out;
}

# Cleaned whole: a secret the bound would split could leave its prefix.
sub _body_preview {
  my ($ctx, $text) = @_;
  my $flat = "$text";
  utf8::decode($flat);
  $flat =~ s/\s+/ /g;
  $flat =~ s/^ | $//g;
  $flat = $ctx->{utility}{clean}->($ctx, $flat);
  $flat = defined $flat ? "$flat" : '';
  return length($flat) > BODY_PREVIEW_LENGTH
    ? substr($flat, 0, BODY_PREVIEW_LENGTH) . '...' : $flat;
}

1;
